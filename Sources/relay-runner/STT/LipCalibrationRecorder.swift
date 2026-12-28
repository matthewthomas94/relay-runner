import Foundation
import Observation
import QuartzCore
import RelayAgentOrb
import TrueWhisper

/// RR-665: records the calibration's sentences one after another through
/// `relay-lipread record`, for `LipCalibrationScreen`. The camera is on from
/// `start` to `stop`, which the screen calls as it comes into view and leaves
/// it. Each sentence is stored as soon as it is mouthed. Use from the main thread.
@Observable
final class LipCalibrationRecorder {
    enum Phase: Equatable {
        /// The user places their face; nothing is recorded.
        case placing
        case recording
        case failed(String)
    }

    /// Why the last take cannot be used, or could not be stored.
    enum Hint: String {
        case noFace = "no_face"
        case faceLost = "face_lost"
        case hardlyMoved = "hardly_moved"
        case tooShort = "too_short"
        case tooLong = "too_long"
        case tooDark = "too_dark"
        case saveFailed = "save_failed"
        case discardFailed = "discard_failed"

        var text: String {
            switch self {
            case .noFace: return "Your face isn't in view. Move into the frame."
            case .faceLost: return "Your face left the frame. Try that one again."
            case .hardlyMoved: return "Your lips hardly moved. Try that one again."
            case .tooShort: return "That was too short for the whole sentence. Try that one again."
            case .tooLong: return "That went on too long. Mouth only the sentence."
            case .tooDark: return "It's too dark to see your lips. Put some light on your face."
            case .saveFailed: return "That one couldn't be saved. Try it again."
            case .discardFailed: return "The last one couldn't be replaced."
            }
        }
    }

    private(set) var phase: Phase = .placing
    private(set) var hint: Hint?
    /// The service has said what is recorded, so that Start can begin.
    private(set) var isReady = false
    /// The numbers of the sentences kept since `start`, newest last. Only
    /// these can be redone.
    private var kept: [Int] = []
    private var isDiscarding = false

    let calibration: LipCalibration
    @ObservationIgnored private let makeTransport: () -> LipReadingTransport
    @ObservationIgnored private let makeSource: () -> SentenceFrameSource
    /// The last sentence is recorded.
    @ObservationIgnored private let onFinish: () -> Void
    @ObservationIgnored private var transport: LipReadingTransport?
    @ObservationIgnored private var source: SentenceFrameSource?
    /// The number of the sentence that was asked for last.
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var person = AgentPersonBehaviour()
    /// Opening and closing the camera blocks.
    private static let cameraQueue = DispatchQueue(label: "com.relayrunner.lip-calibration.camera", qos: .userInitiated)

    init(
        calibration: LipCalibration,
        makeTransport: (() -> LipReadingTransport)? = nil,
        makeSource: @escaping () -> SentenceFrameSource = { SentenceCaptureSession() },
        onFinish: @escaping () -> Void
    ) {
        self.calibration = calibration
        let environment = calibration.environment
        self.makeTransport = makeTransport ?? {
            LipReadingProcess(command: "record", binary: environment.binary, environment: environment.variables)
        }
        self.makeSource = makeSource
        self.onFinish = onFinish
    }

    deinit { stop() }

    var sentence: LipCalibration.Sentence? { calibration.next }
    var total: Int { calibration.sentences.count }
    /// The number of the sentence shown, from 1.
    var number: Int { min(calibration.recorded + 1, total) }
    var canRedo: Bool { phase == .recording && !kept.isEmpty && !isDiscarding }

    // MARK: - The screen

    /// Turns the camera on. The user starts with placing their face.
    func start() {
        guard transport == nil else { return }
        phase = .placing
        hint = nil
        let transport = makeTransport()
        transport.onEvent = { [weak self, weak transport] event in
            DispatchQueue.main.async {
                guard let self, let transport, transport === self.transport else { return }
                self.handle(event)
            }
        }
        transport.onClose = { [weak self, weak transport] in
            DispatchQueue.main.async {
                guard let self, let transport, transport === self.transport else { return }
                self.fail("Your recorded sentences are kept.")
            }
        }
        do { try transport.start() } catch {
            phase = .failed("The lip-reading service is missing. Reinstall Relay Runner.")
            return
        }
        self.transport = transport

        let source = makeSource()
        self.source = source
        source.onFrame = { [weak transport] in transport?.send(frame: $0) }
        Self.cameraQueue.async { [weak self] in
            do { try source.start() } catch {
                DispatchQueue.main.async {
                    guard let self, source === self.source else { return }
                    switch error as? LipCaptureError {
                    case .notAuthorized: self.fail("Relay Runner can't use the camera.")
                    case .noCamera: self.fail("No camera was found.")
                    default: self.fail("The camera couldn't be opened.")
                    }
                }
            }
        }
    }

    /// Turns the camera off. What is recorded stays.
    func stop() {
        transport?.stop()
        transport = nil
        if let source { Self.cameraQueue.async { source.stop() } }
        source = nil
        person.head = nil
        isReady = false
        isDiscarding = false
        kept = []
    }

    private func fail(_ reason: String) {
        stop()
        phase = .failed(reason)
    }

    /// The user's face is in place, or they try again after a failure.
    func begin() {
        guard isReady, phase == .placing else { return }
        phase = .recording
        ask()
    }

    func restart() {
        stop()
        start()
    }

    /// Records the last sentence again.
    func redo() {
        guard canRedo else { return }
        isDiscarding = true
        transport?.send(request: ["op": "discard"])
    }

    /// The person for the time of a frame.
    func person(at time: CFTimeInterval, reduceMotion: Bool) -> AgentPersonPose {
        person.reduceMotion = reduceMotion
        person.advance(to: time)
        return person.pose
    }

    // MARK: - The service

    private func ask() {
        guard let sentence else { return }
        asked += 1
        transport?.send(request: ["op": "sentence", "id": asked, "text": sentence.text, "test": sentence.test])
    }

    private func handle(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "ready":
            calibration.recorderIsReady(with: LipCalibration.takes(in: event))
            isReady = true
        case "face":
            func value(_ name: String) -> Double? { (event[name] as? NSNumber)?.doubleValue }
            if event["found"] as? Bool == true, let x = value("x"), let y = value("y"),
               let turn = value("turn"), let tilt = value("tilt") {
                person.head = .init(x: x, y: y, turn: turn, tilt: tilt)
                if hint == .noFace { hint = nil }
            } else {
                person.head = nil
            }
        case "take" where event["id"] as? Int == asked:
            guard event["usable"] as? Bool == true, let number = event["take"] as? Int, let sentence else {
                hint = (event["reason"] as? String).flatMap(Hint.init)
                return
            }
            calibration.recorderKept(.init(number: number, text: sentence.plain))
            kept.append(number)
            hint = nil
            // `discarded` follows, and is about this one.
            guard !isDiscarding else { return }
            if calibration.isComplete {
                stop()
                onFinish()
            } else {
                ask()
            }
        case "discarded":
            // Also when a take was kept just as Redo was pressed: that one is
            // the newest then, and its sentence is the one to come again.
            let number = event["take"] as? Int ?? 0
            calibration.recorderDiscarded(number)
            kept.removeAll { $0 == number }
            isDiscarding = false
            hint = nil
            ask()
        case "error":
            hint = (event["code"] as? String).flatMap(Hint.init) ?? hint
            if hint == .discardFailed {
                isDiscarding = false
                _ = kept.popLast()
            }
            // Nothing is wanted any more after a take that was not stored.
            if hint == .saveFailed || hint == .discardFailed { ask() }
        default:
            break
        }
    }
}
