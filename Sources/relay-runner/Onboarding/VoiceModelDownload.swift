import Foundation
import Observation

/// RR-570: the Kokoro voice files relay-speech reads, pinned to one
/// Hugging Face revision with their sizes and SHA-256 digests.
enum KokoroVoiceModel {
    static let repository = "fastrtc/kokoro-onnx"
    static let revision = "8d07950c9b6c87ce6809e9bba7bd494336217c2a"

    /// Matches where relay-speech (kokoro.rs) looks for the model.
    static var directory: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/share/kokoro")
    }

    static func files(in directory: URL = directory) -> [RelayDownloadFile] {
        [
            file("kokoro-v1.0.onnx", size: 325_532_387,
                 sha256: "7d5df8ecf7d4b1878015a32686053fd0eebe2bc377234608764cc0ef3636a6c5", in: directory),
            file("voices-v1.0.bin", size: 28_214_398,
                 sha256: "bca610b8308e8d99f32e6fe4197e7ec01679264efed0cac9140fe9c29f1fbf7d", in: directory),
        ]
    }

    static var totalBytes: Int64 { files().reduce(0) { $0 + $1.size } }

    /// Cheap enough for a readiness probe: each file is present at its pinned
    /// size. The download verifies digests before placing a file.
    static func isInstalled(in directory: URL = directory) -> Bool {
        isInstalled(files(in: directory))
    }

    static func isInstalled(_ files: [RelayDownloadFile]) -> Bool {
        files.allSatisfy { RelayDownloader.fileSize($0.destination) == $0.size }
    }

    private static func file(_ name: String, size: Int64, sha256: String, in directory: URL) -> RelayDownloadFile {
        RelayDownloadFile(
            name: name,
            url: URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(name)")!,
            destination: directory.appendingPathComponent(name),
            size: size,
            sha256: sha256
        )
    }
}

/// RR-659: the files True Whisper's sentences mode reads, pinned like the voice
/// model: the lip-reading model from its hosted conversion, and the punctuation
/// model from its publisher.
enum LipReadingModel {
    static let repository = "hidmat/relay-lipread"
    static let revision = "f7a1b3bc9e8ab3f31bd005cdb85cd580ea4e2a96"
    static let punctuationRepository = "1-800-BAD-CODE/punctuation_fullstop_truecase_english"
    static let punctuationRevision = "b26fd1c40e88678859048898218ea4edcc24c84a"

    /// Matches where relay-lipread (files.rs) looks for the model.
    static func directory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment["RELAY_LIPREAD_MODEL_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/relay-runner/models/lipread", isDirectory: true)
    }

    static func files(in directory: URL = directory()) -> [RelayDownloadFile] {
        func file(_ name: String, from path: String, size: Int64, sha256: String) -> RelayDownloadFile {
            RelayDownloadFile(
                name: name,
                url: URL(string: "https://huggingface.co/\(path)")!,
                destination: directory.appendingPathComponent(name),
                size: size,
                sha256: sha256
            )
        }
        let model = "\(repository)/resolve/\(revision)"
        let punctuation = "\(punctuationRepository)/resolve/\(punctuationRevision)"
        return [
            file("encoder.safetensors", from: "\(model)/encoder.safetensors", size: 686_293_816,
                 sha256: "d21732f1f63a4cd118e3de31b2e6b42563e75cb92f3ec6e5a26711e68b190728"),
            file("decoder.safetensors", from: "\(model)/decoder.safetensors", size: 114_976_376,
                 sha256: "4210821511027777e797fc2123da04b68d7df90975fa4fcd80fe753c8c83ab49"),
            file("manifest.json", from: "\(model)/manifest.json", size: 1_030,
                 sha256: "648da9841941200385da293e6c037d8498ca59ffaaafce7004fd824ef511779a"),
            file("dict.wrd.txt", from: "\(model)/dict.wrd.txt", size: 9_801,
                 sha256: "aa0e4c431a21162c1c89f79416209a05219546afb63b6847ea3a26bce155ba4e"),
            file("english.onnx", from: "\(punctuation)/punct_cap_seg_en.onnx", size: 209_532_928,
                 sha256: "dd922d459da618cd324280889740608b76fb3e9e61d3f402291be1251f91421b"),
            file("english.model", from: "\(punctuation)/spe_32k_lc_en.model", size: 587_902,
                 sha256: "9e86d0263de80b3b68327a21f5350c8cdf846e4c4400253c9baf05e3d44871c3"),
        ]
    }

    /// Every file is there in full. A partial download is not installed.
    static func isInstalled(in directory: URL = directory()) -> Bool {
        isInstalled(files(in: directory))
    }

    /// Follows links, which a developer's model folder may hold.
    static func isInstalled(_ files: [RelayDownloadFile]) -> Bool {
        files.allSatisfy { RelayDownloader.fileSize($0.destination.resolvingSymlinksInPath()) == $0.size }
    }
}

/// The download of one model's files, shared by everything that shows it so
/// all see the same bytes: setup and the readiness item for the voice model,
/// `LipReadingModelInstall` for the lip-reading model. Use from the main thread.
@Observable
final class VoiceModelDownload {
    enum State: Equatable {
        case idle
        case downloading(received: Int64)
        case failed(String)
        case finished
    }

    static let shared = VoiceModelDownload()

    private(set) var state: State = .idle
    let files: [RelayDownloadFile]
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    @ObservationIgnored private let downloader: RelayDownloader
    @ObservationIgnored private var task: Task<Void, Never>?
    /// A cancelled download that may still be writing its partial file.
    @ObservationIgnored private var stopping: Task<Void, Never>?
    @ObservationIgnored private var waiting: [(Result<Void, Error>) -> Void] = []

    init(files: [RelayDownloadFile] = KokoroVoiceModel.files(), downloader: RelayDownloader = RelayDownloader()) {
        self.files = files
        self.downloader = downloader
    }

    /// Every file is in place at its pinned size.
    var isInstalled: Bool { KokoroVoiceModel.isInstalled(files) }

    /// Bytes on disk so far, for a progress bar.
    var receivedBytes: Int64 {
        switch state {
        case .downloading(let received): return received
        case .finished: return totalBytes
        case .idle, .failed: return 0
        }
    }

    /// Starts the download, or joins the one running. Answers on the main
    /// thread. RR-620: `redownload` fetches files already in place again.
    func ensure(redownload: Bool = false, completion: @escaping (Result<Void, Error>) -> Void) {
        waiting.append(completion)
        guard task == nil else { return }
        state = .downloading(received: RelayDownloader.bytesOnDisk(files, countingPlaced: !redownload))
        let files = files
        let downloader = downloader
        let stopping = stopping
        self.stopping = nil
        task = Task.detached { [weak self] in
            await stopping?.value
            let result: Result<Void, Error>
            do {
                try await downloader.download(files, redownload: redownload) { received in
                    DispatchQueue.main.async {
                        guard let self, case .downloading = self.state else { return }
                        self.state = .downloading(received: received)
                    }
                }
                result = .success(())
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                // `cancel` already answered for this one.
                if !Task.isCancelled { self?.finish(result) }
            }
        }
    }

    /// Stops the download, or puts away its failure. What is on disk stays,
    /// and the next `ensure` continues from it.
    func cancel() {
        if case .failed = state { state = .idle }
        guard let running = task else { return }
        running.cancel()
        stopping = running
        task = nil
        state = .idle
        answer(.failure(CancellationError()))
    }

    /// Deletes the files and what was downloaded of them.
    func remove() {
        cancel()
        for file in files {
            try? FileManager.default.removeItem(at: file.destination)
            try? FileManager.default.removeItem(at: file.partial)
        }
        state = .idle
    }

    private func finish(_ result: Result<Void, Error>) {
        task = nil
        switch result {
        case .success: state = .finished
        case .failure(let error): state = .failed(error.localizedDescription)
        }
        answer(result)
    }

    private func answer(_ result: Result<Void, Error>) {
        let callers = waiting
        waiting = []
        callers.forEach { $0(result) }
    }
}
