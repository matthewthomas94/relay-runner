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

/// The voice model download, shared by setup and the readiness item so both
/// see the same bytes. Use from the main thread.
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
        task = Task.detached { [weak self] in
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
            await MainActor.run { self?.finish(result) }
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        task = nil
        switch result {
        case .success: state = .finished
        case .failure(let error): state = .failed(error.localizedDescription)
        }
        let callers = waiting
        waiting = []
        callers.forEach { $0(result) }
    }
}
