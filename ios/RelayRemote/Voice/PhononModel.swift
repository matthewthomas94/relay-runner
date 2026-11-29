import FluidAudio
import Foundation
import Network
import RelayRemoteKit

/// RR-558: Phonon 2 on the phone. Downloads the model (about 360 MB, never
/// bundled) into FluidAudio's own cache after install, prepares it on the
/// Neural Engine and runs a short smoke transcription before it is `ready`.
/// Until then `SpeechRecognizer` uses Apple's recognizer, so talking always
/// works. Owned by `AppModel`, so the download does not depend on pairing.
///
/// RR-559: the loaded model takes about 350 MB while it transcribes, so it
/// is in memory only around speech. `warm()` loads it when the user is about
/// to talk, it is unloaded after `idleDelay` without speech and when the app
/// goes to the background, and never while an utterance is open. Unloaded,
/// the status stays `ready`: the files are cached and checked, and the next
/// press loads them again. (iOS returns most of that memory by itself about
/// 10 s after the last transcription; measurements in ios/README.md.)
@MainActor
@Observable
final class PhononModel {
    enum Status: Equatable {
        /// Not started, or released.
        case idle
        /// Low Data Mode is on: the download waits for a network without it.
        case waitingForWiFi
        case downloading(Double)
        /// Loading onto the Neural Engine and the smoke transcription.
        case preparing
        /// Downloaded and checked. In memory only around speech (`isLoaded`).
        case ready
        /// A short reason, shown in Settings with Retry.
        case failed(String)
    }

    /// One transcription of 16 kHz mono samples, returning the raw text.
    typealias Transcribe = @Sendable ([Float]) async throws -> String

    /// The model's I/O, faked in tests.
    struct Loader: Sendable {
        /// Whether the cache lacks any of the model's files.
        var needsDownload: @Sendable () -> Bool
        /// Downloads into the cache, reporting the fraction done. `force`
        /// deletes the cache first.
        var download: @Sendable (_ force: Bool, _ progress: @escaping @Sendable (Double) -> Void) async throws -> Void
        /// Loads the cached model and runs the smoke transcription.
        var load: @Sendable () async throws -> Transcribe
    }

    /// Low Data Mode, faked in tests.
    struct Network: Sendable {
        var isConstrained: @Sendable () -> Bool
        var waitUntilUnconstrained: @Sendable () async -> Void
        var waitUntilConstrained: @Sendable () async -> Void
    }

    enum Failure: Error, Equatable {
        case offline
        case noSpace
        case download
        case preparation
        case smoke

        var reason: String {
            switch self {
            case .offline: return "No internet connection."
            case .noSpace: return "Not enough free space. It needs about 400 MB."
            case .download: return "The download failed."
            case .preparation: return "It could not be prepared on this iPhone."
            case .smoke: return "Its test transcription failed."
            }
        }

        /// A broken cache is downloaded again on Retry; an interrupted
        /// download carries on with the files it already has.
        var redownloads: Bool { self == .preparation || self == .smoke }
    }

    /// How long an opening utterance waits for a load from the cache, its
    /// audio held meanwhile, before Apple's recognizer takes it
    /// (`SpeechRecognizer.startUtterance`). A reload took 0.16 to 0.43 s on
    /// an iPhone 17 Pro (29 Nov 2026), less than the second of audio Phonon
    /// needs for its first partial.
    static let reloadWait: Duration = .seconds(2)

    private(set) var status = Status.idle
    /// The loaded model. An utterance keeps its own reference, so unloading
    /// never interrupts one in progress.
    @ObservationIgnored private(set) var transcribe: Transcribe?
    /// How long the loaded model is kept with no speech: the pauses of a
    /// conversation, so most turns do not reload it.
    @ObservationIgnored private let idleDelay: Duration
    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private let network: Network
    @ObservationIgnored private let log: RemoteLogger
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var attempt: UUID?
    @ObservationIgnored private var lastFailure: Failure?
    @ObservationIgnored private var idleUnload: Task<Void, Never>?
    @ObservationIgnored private var isSpeaking = false
    @ObservationIgnored private var isBackground = false

    init(loader: Loader = .live, network: Network = .live, log: RemoteLogger = .system,
         idleDelay: Duration = .seconds(60)) {
        self.loader = loader
        self.network = network
        self.log = log
        self.idleDelay = idleDelay
    }

    /// In memory and usable now.
    var isLoaded: Bool { status == .ready && transcribe != nil }

    /// Downloads and prepares the model, or loads it again after an unload,
    /// unless that is under way, done, or failed (failure waits for `retry`).
    func start() {
        guard status == .idle || (status == .ready && transcribe == nil), task == nil else { return }
        run(force: false)
    }

    // MARK: - In memory only around speech (RR-559)

    /// The user is about to talk (the voice surface came up, the composer
    /// took focus): loads the model, and keeps it for `idleDelay` from now.
    func warm() {
        start()
        settleIdle()
    }

    /// An utterance opened: the model loads and stays until it has ended.
    func speechBegan() {
        isSpeaking = true
        start()
        settleIdle()
    }

    func speechEnded() {
        isSpeaking = false
        settleIdle()
    }

    /// In the background the model is unloaded as soon as no one is talking.
    func setBackground(_ background: Bool) {
        isBackground = background
        settleIdle()
    }

    /// Waits up to `limit` (nil: as long as it takes) for a load from the
    /// cache that is under way. Returns at once when there is none, so never
    /// for a download.
    func loaded(within limit: Duration?) async {
        let deadline = limit.map { ContinuousClock.now + $0 }
        while status == .ready, transcribe == nil, task != nil, !Task.isCancelled {
            if let deadline, ContinuousClock.now >= deadline { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Unloads now in the background, after `idleDelay` in the foreground,
    /// and not at all while the user is talking.
    private func settleIdle() {
        idleUnload?.cancel()
        idleUnload = nil
        guard !isSpeaking, status == .ready else { return }
        if isBackground {
            unload()
        } else if transcribe != nil {
            idleUnload = Task { [weak self, idleDelay] in
                try? await Task.sleep(for: idleDelay)
                guard !Task.isCancelled else { return }
                self?.unload()
            }
        }
    }

    /// Frees the model's memory and stops a load from the cache. The status
    /// stays `ready`; `start()` loads the model again.
    private func unload() {
        guard status == .ready, transcribe != nil || task != nil else { return }
        task?.cancel()
        task = nil
        transcribe = nil
        log("phonon.unloaded")
    }

    /// Settings' Retry after a failure.
    func retry() {
        guard case .failed = status, task == nil else { return }
        run(force: lastFailure?.redownloads ?? false)
    }

    /// Stops a download and frees the model's memory (Apple chosen, memory
    /// warning). The files stay cached; `start()` loads them again without
    /// downloading.
    func release() {
        idleUnload?.cancel()
        idleUnload = nil
        task?.cancel()
        task = nil
        guard transcribe != nil || status != .idle else { return }
        if case .failed = status { return }
        transcribe = nil
        status = .idle
        log("phonon.released")
    }

    /// Waits for the current attempt, for tests.
    func settle() async {
        await task?.value
    }

    // MARK: - Internals

    private func run(force: Bool) {
        let attempt = UUID()
        self.attempt = attempt
        task = Task { [weak self] in
            await self?.prepare(force: force)
            // A release may have started a newer attempt meanwhile.
            if self?.attempt == attempt { self?.task = nil }
        }
    }

    private func prepare(force: Bool) async {
        let started = ContinuousClock.now
        let before = Self.footprintMB()
        do {
            if force || loader.needsDownload() {
                try await download(force: force)
            }
            try Task.checkCancellation()
            // Loading again after an unload stays `ready`.
            if status != .ready { status = .preparing }
            let transcribe = try await loader.load()
            try Task.checkCancellation()
            self.transcribe = transcribe
            lastFailure = nil
            status = .ready
            let elapsed = (ContinuousClock.now - started).components
            let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            log("phonon.ready ms=\(ms) before_mb=\(before) after_mb=\(Self.footprintMB())")
            settleIdle()
        } catch is CancellationError {
            // Released or unloaded while preparing; `start()` begins again.
        } catch {
            // An unload does not wait for the load it stops; that load's
            // failure is not this model's.
            guard !Task.isCancelled else { return }
            let failure = error as? Failure ?? .download
            lastFailure = failure
            status = .failed(failure.reason)
            log("phonon.failed \(failure)")
        }
    }

    /// Downloads while the network allows it. Low Data Mode turning on
    /// pauses the download until it is off again.
    private func download(force: Bool) async throws {
        var force = force
        while true {
            if network.isConstrained() {
                status = .waitingForWiFi
                log("phonon.waiting_for_wifi")
                await network.waitUntilUnconstrained()
                try Task.checkCancellation()
            }
            if case .downloading = status {} else { status = .downloading(0) }
            let loader = loader
            let network = network
            let forced = force
            let progress: @Sendable (Double) -> Void = { fraction in
                Task { @MainActor [weak self] in self?.downloadProgressed(fraction) }
            }
            let fetch = Task { try await loader.download(forced, progress) }
            let watcher = Task {
                await network.waitUntilConstrained()
                if !Task.isCancelled { fetch.cancel() }
            }
            defer { watcher.cancel() }
            do {
                try await withTaskCancellationHandler {
                    try await fetch.value
                } onCancel: {
                    fetch.cancel()
                }
                return
            } catch {
                // Low Data Mode came on mid-download: wait, then carry on.
                guard !Task.isCancelled, network.isConstrained() else { throw error }
                force = false
            }
        }
    }

    private func downloadProgressed(_ fraction: Double) {
        guard case .downloading(let shown) = status, fraction > shown else { return }
        status = .downloading(min(fraction, 1))
    }

    /// The app's memory footprint, as Xcode's gauge and Instruments show it.
    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }
}

extension PhononModel.Status {
    /// Settings' line under Speech Recognition while Phonon 2 is chosen.
    var settingsLine: String {
        switch self {
        case .idle:
            return "Phonon 2: waiting to start. Apple's recognizer is used until it is ready."
        case .waitingForWiFi:
            return "Phonon 2: waiting for Wi-Fi, as Low Data Mode is on. Apple's recognizer is used until then."
        case .downloading(let fraction):
            return "Phonon 2: downloading \(Int(fraction * 100))%. Apple's recognizer is used until it is ready."
        case .preparing:
            return "Phonon 2: preparing. Apple's recognizer is used until it is ready."
        case .ready:
            return "Phonon 2: ready."
        case .failed(let reason):
            return "Phonon 2 is not available. \(reason) Apple's recognizer is in use."
        }
    }
}

// MARK: - FluidAudio

extension PhononModel.Loader {
    /// The Mac's pinned Phonon revision (`STTModelPreparation.phononRevision`),
    /// so both devices run the same model.
    static let repository = "FluidInference/phonon-2-coreml"
    static let revision = "a812a0dfef205660787ef6234317ab79acf4d5d6"
    /// About the model directory's size plus room to unpack.
    static let requiredBytes: Int64 = 400_000_000

    static let live = PhononModel.Loader(
        needsDownload: {
            !AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .phonon2), version: .phonon2)
        },
        download: { force, progress in
            pinRevision()
            let directory = AsrModels.defaultCacheDirectory(for: .phonon2)
            if let capacity = availableCapacity(near: directory), capacity < requiredBytes {
                throw PhononModel.Failure.noSpace
            }
            let tracker = PhononDownloadProgress()
            do {
                try await AsrModels.download(to: directory, force: force, version: .phonon2) { update in
                    progress(tracker.overall(update))
                }
            } catch {
                throw classify(error)
            }
            // 360 MB that can be downloaded again does not belong in a backup.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = directory
            try? url.setResourceValues(values)
        },
        load: {
            let directory = AsrModels.defaultCacheDirectory(for: .phonon2)
            let manager = AsrManager()
            do {
                // Exactly the cached files: no network.
                let models = try AsrModels.loadLocal(from: directory, version: .phonon2)
                try await manager.loadModels(models)
            } catch {
                throw PhononModel.Failure.preparation
            }
            let transcribe: PhononModel.Transcribe = { samples in
                // Each snapshot is independent, so each gets a fresh decoder state.
                var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
                return try await manager.transcribe(samples, decoderState: &state).text
            }
            do {
                // One second of silence through the whole pipeline.
                _ = try await transcribe([Float](repeating: 0, count: 16_000))
            } catch {
                await manager.cleanup()
                throw PhononModel.Failure.smoke
            }
            return transcribe
        }
    )

    private static let pinLock = NSLock()

    private static func pinRevision() {
        pinLock.withLock {
            if ModelRegistry.revisionOverrides[repository] != revision {
                ModelRegistry.revisionOverrides[repository] = revision
            }
        }
    }

    private static func availableCapacity(near directory: URL) -> Int64? {
        var url = directory
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
        }
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    private static func classify(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if let url = error as? URLError {
            return url.code == .cancelled ? CancellationError() : PhononModel.Failure.offline
        }
        if case DownloadError.networkDisabled? = error as? DownloadError { return PhononModel.Failure.offline }
        let ns = error as NSError
        if (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC))
            || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError) {
            return PhononModel.Failure.noSpace
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return classify(underlying) }
        return PhononModel.Failure.download
    }
}

/// One overall fraction for FluidAudio's Phonon download. `AsrModels.download`
/// fetches the four model components one after another, each reporting its
/// own fraction from zero (half for the download, half for compiling), so the
/// components are weighted by their size.
final class PhononDownloadProgress: @unchecked Sendable {
    /// Preprocessor, encoder, decoder and joint, in download order (bytes,
    /// from the Mac's pinned manifest).
    static let componentBytes: [Double] = [522_823, 320_625_064, 23_618_899, 12_655_370]

    private let lock = NSLock()
    private var component = 0
    private var started = false
    private var shown = 0.0

    func overall(_ update: DownloadProgress) -> Double {
        let isListing: Bool
        let isCompiling: Bool
        switch update.phase {
        case .listing: (isListing, isCompiling) = (true, false)
        case .downloading: (isListing, isCompiling) = (false, false)
        case .compiling: (isListing, isCompiling) = (false, true)
        }
        return overall(fraction: update.fractionCompleted, isListing: isListing, isCompiling: isCompiling)
    }

    /// `fraction` is the current component's own; a listing after progress
    /// starts the next component. Never goes backwards.
    func overall(fraction: Double, isListing: Bool, isCompiling: Bool) -> Double {
        lock.withLock {
            let weights = Self.componentBytes
            if isListing {
                if started { component = min(component + 1, weights.count - 1) }
                started = true
            }
            let share = isCompiling ? 1 : min(max(fraction / 0.5, 0), 1)
            let total = weights.reduce(0, +)
            let done = weights.prefix(component).reduce(0, +) + share * weights[component]
            shown = max(shown, min(done / total, 1))
            return shown
        }
    }
}

// MARK: - Low Data Mode

extension PhononModel.Network {
    static var live: PhononModel.Network {
        let monitor = ConstrainedPathMonitor()
        return PhononModel.Network(
            isConstrained: { monitor.isConstrained },
            waitUntilUnconstrained: { await monitor.wait(constrained: false) },
            waitUntilConstrained: { await monitor.wait(constrained: true) }
        )
    }
}

/// Whether the current path is constrained (Low Data Mode), and waits for a change.
private final class ConstrainedPathMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var constrained: Bool
    private var waiters: [UUID: (wanted: Bool, continuation: CheckedContinuation<Void, Never>)] = [:]

    init() {
        constrained = monitor.currentPath.isConstrained
        monitor.pathUpdateHandler = { [weak self] path in self?.update(path.isConstrained) }
        monitor.start(queue: DispatchQueue(label: "relay-remote.phonon-path"))
    }

    deinit { monitor.cancel() }

    var isConstrained: Bool { lock.withLock { constrained } }

    /// Returns once the path's Low Data Mode matches `wanted`, or on cancellation.
    func wait(constrained wanted: Bool) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let now: Bool = lock.withLock {
                    if constrained == wanted || Task.isCancelled { return true }
                    waiters[id] = (wanted, continuation)
                    return false
                }
                if now { continuation.resume() }
            }
        } onCancel: {
            lock.withLock { waiters.removeValue(forKey: id) }?.continuation.resume()
        }
    }

    private func update(_ isConstrained: Bool) {
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            constrained = isConstrained
            let matching = waiters.filter { $0.value.wanted == isConstrained }
            for id in matching.keys { waiters[id] = nil }
            return matching.values.map(\.continuation)
        }
        ready.forEach { $0.resume() }
    }
}
