import Foundation
import Observation
import TrueWhisper

/// RR-665: the user's lip calibration as the app sees it: which sentences are
/// recorded, the training that follows by itself in the background, and what
/// came of it. `relay-lipread` does the work and keeps the files;
/// docs/specs/lipread-calibration.md has its commands. Use from the main thread.
@Observable
final class LipCalibration {
    /// One of the sentences to mouth. `relay-lipread sentences` has the list,
    /// and so how many there are.
    struct Sentence: Equatable, Decodable {
        var text: String
        /// It tests the personal reader and is never trained on.
        var test: Bool

        /// As relay-lipread stores it.
        var plain: String {
            let kept = text.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "'" ? $0 : " " }
            return String(kept).split(separator: " ").joined(separator: " ")
        }
    }

    struct Take: Equatable {
        var number: Int
        var text: String
    }

    /// What the last test found, on the sentences that were not practised.
    struct Outcome: Hashable {
        var words: Int
        var standardErrors: Int
        var personalErrors: Int
        /// The personal reader is the one lip reading uses.
        var isOn: Bool
        /// It was good enough to be kept.
        var helped: Bool

        static func inHundred(_ errors: Int, of words: Int) -> Int {
            Int((Double(errors) * 100 / Double(max(words, 1))).rounded())
        }
    }

    /// Where the calibration stands, for its row in Settings.
    enum State: Hashable {
        /// Not read yet.
        case unknown
        /// This app has no lip-reading service.
        case unavailable
        case notCalibrated
        /// So many sentences of this round are recorded.
        case partlyRecorded(Int)
        case waitingForModel
        /// Lips are being read, which comes first.
        case waitingForLipReading
        case training
        case trainingFailed
        case calibrated(Outcome)
    }

    struct Environment {
        /// Nil when the service is missing, and in tests that do not want one.
        var binary: URL? = LipReadingProcess.binaryURL()
        var variables: [String: String] = ProcessInfo.processInfo.environment
        var isModelInstalled: () -> Bool
        /// Stops the live service, which holds the personal reader it loaded.
        var stopService: () -> Void
        /// A training has put a personal reader in use.
        var turnedOn: () -> Void = {}
        /// How long to wait before asking for the model again while lips are read.
        var retryDelay: TimeInterval = 30
        var defaults: UserDefaults = .standard
    }

    /// Set from the first sentence recorded after a test until the next test,
    /// so that a quit does not lose the training those sentences are for.
    static let newTakesKey = "lipCalibrationHasNewTakes"

    private(set) var sentences: [Sentence] = []
    private(set) var takes: [Take] = []
    private(set) var outcome: Outcome?
    private(set) var trainingProgress = 0.0
    private(set) var deletionFailed = false

    private var isLoaded = false
    private var isTraining = false
    private var isBlocked = false
    private var trainingFailed = false
    private var hasNewTakes: Bool {
        didSet { environment.defaults.set(hasNewTakes, forKey: Self.newTakesKey) }
    }

    @ObservationIgnored let environment: Environment
    @ObservationIgnored private var trainer: Process?
    /// The app stopped the trainer itself.
    @ObservationIgnored private var wasStopped = false
    @ObservationIgnored private var afterTraining: [() -> Void] = []
    @ObservationIgnored private var retry: DispatchWorkItem?
    @ObservationIgnored private var refreshes = 0
    @ObservationIgnored private var isDeleting = false

    init(environment: Environment) {
        self.environment = environment
        hasNewTakes = environment.defaults.bool(forKey: Self.newTakesKey)
    }

    // MARK: - Where it stands

    var state: State {
        if environment.binary == nil { return .unavailable }
        guard isLoaded else { return .unknown }
        guard isComplete else {
            return recorded > 0 ? .partlyRecorded(recorded) : .notCalibrated
        }
        if isTraining { return .training }
        guard needsTraining else { return outcome.map(State.calibrated) ?? .notCalibrated }
        if trainingFailed { return .trainingFailed }
        return environment.isModelInstalled() ? .waitingForLipReading : .waitingForModel
    }

    /// How often each sentence was recorded. Calibrating again records them
    /// all once more, so the round in progress has those above the least.
    private var counts: [Int] {
        let recorded = Dictionary(grouping: takes, by: \.text).mapValues(\.count)
        return sentences.map { recorded[$0.plain] ?? 0 }
    }

    /// The sentences recorded in the round in progress.
    var recorded: Int {
        let counts = counts
        let least = counts.min() ?? 0
        return counts.filter { $0 > least }.count
    }

    /// Every sentence is recorded, and as often as the others.
    var isComplete: Bool {
        let counts = counts
        return (counts.min() ?? 0) > 0 && recorded == 0
    }

    /// The first sentence that is missing in the round in progress.
    var next: Sentence? {
        let counts = counts
        let least = counts.min() ?? 0
        return zip(sentences, counts).first { $1 == least }?.0
    }

    private var needsTraining: Bool { isComplete && (outcome == nil || hasNewTakes) }

    // MARK: - Reading it

    /// `RELAY_LIPREAD_CALIBRATION_DIR`, else where relay-lipread keeps it.
    private var folder: URL {
        if let path = environment.variables["RELAY_LIPREAD_CALIBRATION_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/relay-runner/lip-calibration", isDirectory: true)
    }

    /// At launch and when the model is there: goes on with a training that
    /// waits. Nothing runs for a user who never calibrated.
    func resume() {
        if FileManager.default.fileExists(atPath: folder.path) { refresh() }
    }

    /// Reads what is recorded, and trains when that is still to be done.
    func refresh(then done: @escaping () -> Void = {}) {
        guard let binary = environment.binary else { return done() }
        refreshes += 1
        let refresh = refreshes
        let variables = environment.variables
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sentences = Self.output(of: binary, ["sentences"], variables)
                .flatMap { try? JSONDecoder().decode([Sentence].self, from: $0) }
            let status = Self.output(of: binary, ["calibration"], variables)
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                guard let self else { return }
                if refresh == self.refreshes, let sentences, let status {
                    self.sentences = sentences
                    self.takes = Self.takes(in: status)
                    self.outcome = Self.outcome(in: status)
                    self.isLoaded = true
                    self.trainIfNeeded()
                }
                done()
            }
        }
    }

    static func takes(in event: [String: Any]) -> [Take] {
        (event["takes"] as? [[String: Any]] ?? []).compactMap { take in
            guard let number = take["take"] as? Int, let text = take["text"] as? String else { return nil }
            return Take(number: number, text: text)
        }
    }

    /// Of a `result` event or of `calibration`; nil before the first test.
    static func outcome(in event: [String: Any]) -> Outcome? {
        func errors(_ reader: String) -> Int? { (event[reader] as? [String: Any])?["errors"] as? Int }
        guard let words = event["words"] as? Int, let standard = errors("standard"),
              let personal = errors("personal") else { return nil }
        let isOn = event["in_use"] as? String == "personal"
        // Without the model relay-lipread uses no personal reader, though one is
        // kept. It keeps one that makes at least two errors fewer.
        return Outcome(words: words, standardErrors: standard, personalErrors: personal,
                       isOn: isOn, helped: isOn || personal + 2 <= standard)
    }

    private static func output(of binary: URL, _ arguments: [String], _ variables: [String: String]) -> Data? {
        let process = Process(), pipe = Pipe()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = variables
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    // MARK: - Recording

    // `LipCalibrationRecorder` says what relay-lipread has stored, so that
    // nothing needs to be read again.

    func recorderIsReady(with takes: [Take]) {
        // What a refresh still brings would be older.
        refreshes += 1
        self.takes = takes
    }

    func recorderKept(_ take: Take) {
        takes.append(take)
        hasNewTakes = true
        trainingFailed = false
    }

    func recorderDiscarded(_ number: Int) { takes.removeAll { $0.number == number } }

    // MARK: - Training

    /// Trains when there is something new to train on, the model is there and
    /// nothing of it runs yet. Called whenever one of these may have changed.
    func trainIfNeeded() {
        guard isLoaded, needsTraining, trainer == nil, !trainingFailed, !isDeleting,
              environment.isModelInstalled(), let binary = environment.binary else { return }
        retry?.cancel()
        retry = nil
        let process = Process(), pipe = Pipe()
        process.executableURL = binary
        process.arguments = ["train"]
        process.environment = environment.variables
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        guard (try? process.run()) != nil else {
            trainingFailed = true
            return
        }
        trainer = process
        isTraining = !isBlocked
        wasStopped = false
        trainingProgress = 0
        let output = pipe.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var last: [String: Any] = [:]
            var pending = Data()
            while true {
                let data = output.availableData
                if data.isEmpty { break }
                pending.append(data)
                while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = Data(pending[pending.startIndex..<end])
                    pending = Data(pending[pending.index(after: end)...])
                    guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                    last = event
                    DispatchQueue.main.async { self?.trainerSaid(event) }
                }
            }
            process.waitUntilExit()
            let ending = last
            DispatchQueue.main.async { self?.trainerEnded(after: ending) }
        }
    }

    private func trainerSaid(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "started":
            isBlocked = false
            isTraining = true
        case "progress":
            trainingProgress = (event["done"] as? NSNumber)?.doubleValue ?? trainingProgress
        default:
            break
        }
    }

    private func trainerEnded(after event: [String: Any]) {
        trainer = nil
        isTraining = false
        switch (event["event"] as? String, event["reason"] as? String ?? event["code"] as? String) {
        case ("result", _):
            outcome = Self.outcome(in: event)
            hasNewTakes = false
            if outcome?.isOn == true { environment.turnedOn() }
        case ("stopped", _), ("error", "model_in_use"), ("error", "already_training"):
            // Lip reading comes first. It lets go of the model some minutes
            // after its last use, and nothing tells when.
            if !wasStopped { tryAgainLater() }
        default:
            NSLog("[LipCalibration] Training failed: \(event["code"] as? String ?? "no result")")
            trainingFailed = true
        }
        let waiting = afterTraining
        afterTraining = []
        waiting.forEach { $0() }
        if !isBlocked { trainIfNeeded() }
    }

    private func tryAgainLater() {
        isBlocked = true
        let work = DispatchWorkItem { [weak self] in self?.trainIfNeeded() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + environment.retryDelay, execute: work)
    }

    /// The user asks again after a failure.
    func retryTraining() {
        trainingFailed = false
        trainIfNeeded()
    }

    /// Before the model's files go. The training starts over once they are back.
    func stopTraining(then done: @escaping () -> Void = {}) {
        guard let trainer else { return done() }
        wasStopped = true
        afterTraining.append(done)
        trainer.terminate()
    }

    // MARK: - Deleting

    /// Deletes the recordings, the scores and the personal reader.
    func delete() {
        guard let binary = environment.binary, !isDeleting else { return }
        isDeleting = true
        deletionFailed = false
        retry?.cancel()
        retry = nil
        isBlocked = false
        let usesPersonal = outcome?.isOn == true
        stopTraining { [self] in
            if usesPersonal { environment.stopService() }
            let variables = environment.variables
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let isDone = Self.output(of: binary, ["delete-calibration"], variables) != nil
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isDeleting = false
                    self.deletionFailed = !isDone
                    if isDone {
                        self.takes = []
                        self.outcome = nil
                        self.hasNewTakes = false
                        self.trainingFailed = false
                    }
                    self.refresh()
                }
            }
        }
    }
}
