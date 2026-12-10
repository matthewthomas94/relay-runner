import AVFoundation
import Foundation

/// The playback a digest player drives; `AVAudioPlayer` in the app, a fake
/// in tests.
protocol DigestAudioEngine: AnyObject {
    var currentTime: TimeInterval { get set }
    var duration: TimeInterval { get }
    var isPlaying: Bool { get }
    var rate: Float { get set }
    @discardableResult func play() -> Bool
    func pause()
    func stop()
}

extension AVAudioPlayer: DigestAudioEngine {}

/// The speeds the player offers.
enum DigestPlaybackSpeed: Float, CaseIterable, Identifiable {
    case normal = 1
    case faster = 1.25
    case fast = 1.5
    case double = 2

    var id: Float { rawValue }

    var label: String {
        switch self {
        case .normal: return "1×"
        case .faster: return "1.25×"
        case .fast: return "1.5×"
        case .double: return "2×"
        }
    }
}

/// RR-627: the Mac app's audio player for one digest at a time. It belongs to
/// the Workspace's model rather than a view, so it keeps playing when the
/// user switches tabs, and it stops when its digest is deleted.
@Observable
final class DigestPlayer {
    typealias EngineFactory = (URL) throws -> DigestAudioEngine

    static let skipInterval: TimeInterval = 15
    /// How often the elapsed time and highlighted turn follow the audio.
    static let tickInterval: TimeInterval = 0.2

    private(set) var digestID: String?
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var speed: DigestPlaybackSpeed = .normal
    private(set) var timings: DigestTimings?
    private(set) var errorMessage: String?

    @ObservationIgnored private var engine: DigestAudioEngine?
    @ObservationIgnored private let makeEngine: EngineFactory
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// False in tests, which call `tick()` themselves.
    @ObservationIgnored private let schedulesTicks: Bool

    init(
        makeEngine: @escaping EngineFactory = { url in
            let player = try AVAudioPlayer(contentsOf: url)
            player.enableRate = true
            player.prepareToPlay()
            return player
        },
        schedulesTicks: Bool = true
    ) {
        self.makeEngine = makeEngine
        self.schedulesTicks = schedulesTicks
    }

    deinit {
        ticker?.cancel()
    }

    var remaining: TimeInterval { max(0, duration - currentTime) }

    /// The turn the transcript highlights.
    var currentTurnIndex: Int? { timings?.turnIndex(at: currentTime) }

    var currentChapterIndex: Int? { timings?.chapterIndex(at: currentTime) }

    func isLoaded(_ digestID: String) -> Bool {
        self.digestID == digestID && engine != nil
    }

    /// Opens a digest's audio, paused at its start. The digest already
    /// loaded is left playing.
    @MainActor
    func load(digestID: String, audioURL: URL, timings: DigestTimings?) {
        if self.digestID == digestID, engine != nil {
            self.timings = timings
            return
        }
        unload()
        self.digestID = digestID
        self.timings = timings
        do {
            let engine = try makeEngine(audioURL)
            engine.rate = speed.rawValue
            self.engine = engine
            duration = engine.duration > 0 ? engine.duration : (timings?.duration ?? 0)
            errorMessage = nil
        } catch {
            errorMessage = "This digest's audio could not be opened."
        }
    }

    /// Stops and forgets the digest, as when it is deleted.
    @MainActor
    func unload() {
        stopTicking()
        engine?.stop()
        engine = nil
        digestID = nil
        timings = nil
        currentTime = 0
        duration = 0
        isPlaying = false
        errorMessage = nil
    }

    @MainActor
    func togglePlayback() {
        isPlaying ? pause() : play()
    }

    @MainActor
    func play() {
        guard let engine else { return }
        if duration > 0, currentTime >= duration - 0.05 {
            engine.currentTime = 0
            currentTime = 0
        }
        engine.rate = speed.rawValue
        isPlaying = engine.play()
        if isPlaying { startTicking() }
    }

    @MainActor
    func pause() {
        engine?.pause()
        isPlaying = false
        stopTicking()
        syncTime()
    }

    @MainActor
    func skip(by seconds: TimeInterval) {
        seek(to: currentTime + seconds)
    }

    @MainActor
    func seek(to time: TimeInterval) {
        guard let engine else { return }
        let clamped = min(max(0, time), max(0, duration))
        engine.currentTime = clamped
        currentTime = clamped
    }

    /// Jumps to where a turn starts, as clicking it in the transcript does.
    @MainActor
    func seek(toTurn index: Int) {
        guard let turns = timings?.turns, turns.indices.contains(index) else { return }
        seek(to: turns[index].start)
    }

    @MainActor
    func seek(toChapter index: Int) {
        guard let chapters = timings?.chapters, chapters.indices.contains(index) else { return }
        seek(to: chapters[index].start)
    }

    @MainActor
    func setSpeed(_ speed: DigestPlaybackSpeed) {
        self.speed = speed
        engine?.rate = speed.rawValue
    }

    /// Follows the audio: its time, and its end.
    @MainActor
    func tick() {
        guard let engine else { return }
        syncTime()
        if isPlaying, !engine.isPlaying {
            // The audio reached its end.
            isPlaying = false
            stopTicking()
            currentTime = duration
        }
    }

    @MainActor
    private func syncTime() {
        guard let engine else { return }
        let time = engine.currentTime
        if abs(time - currentTime) > 0.001 { currentTime = time }
    }

    @MainActor
    private func startTicking() {
        guard schedulesTicks, ticker == nil else { return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.tickInterval))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    @MainActor
    private func stopTicking() {
        ticker?.cancel()
        ticker = nil
    }
}
