import CryptoKit
import Foundation
import Network
import XCTest
@testable import relay_runner

/// RR-570: the in-app downloader against a local HTTP server that can drop,
/// stall, corrupt or refuse responses, and stand in for a proxy.
final class RelayDownloaderTests: XCTestCase {
    private var server: LocalDownloadServer!
    private var directory: URL!
    private let body = Data((0..<(2 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    private var half: Int { body.count / 2 }

    override func setUpWithError() throws {
        server = try LocalDownloadServer(body: body)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rr570-downloads-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    private var file: RelayDownloadFile {
        RelayDownloadFile(
            name: "model.bin",
            url: server.url(path: "/model.bin"),
            destination: directory.appendingPathComponent("model.bin"),
            size: Int64(body.count),
            sha256: SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        )
    }

    private func downloader(
        configuration: URLSessionConfiguration = RelayDownloader.sessionConfiguration(),
        capacity: Int64? = nil,
        connectTimeout: TimeInterval = 5,
        stallTimeout: TimeInterval = 5
    ) -> RelayDownloader {
        var policy = RelayDownloader.Policy()
        policy.connectTimeout = connectTimeout
        policy.stallTimeout = stallTimeout
        policy.retryDelays = [0]
        return RelayDownloader(
            configuration: configuration,
            policy: policy,
            availableCapacity: { _ in capacity },
            sleep: { _ in }
        )
    }

    private func assertPlaced(file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try Data(contentsOf: self.file.destination), body, file: file, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: self.file.partial.path), file: file, line: line)
    }

    // MARK: - Resume

    func testNetworkCutHalfwayAndRestoredResumesInsteadOfRestarting() async throws {
        // The connection drops at 50%, then the network is down for two
        // attempts before it comes back.
        server.plan = [.cutAfter(half), .refuse, .refuse]
        let progress = ProgressLog()

        try await downloader().download([file]) { progress.append($0) }

        try assertPlaced()
        let ranges = server.requests.map(\.range)
        XCTAssertEqual(ranges.first, .some(nil), "the first request asks for the whole file")
        XCTAssertEqual(ranges.last, "bytes=\(half)-", "the last request continues from the dropped byte")
        XCTAssertEqual(server.bodyBytesSent, body.count, "no byte is fetched twice")
        XCTAssertEqual(progress.values.last, Int64(body.count))
        XCTAssertFalse(progress.values.drop { $0 < Int64(half) }.contains { $0 < Int64(half) },
                       "progress never goes back once half the file is on disk")
    }

    func testPartialFileFromAnEarlierRunIsResumed() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.prefix(half).write(to: file.partial)

        try await downloader().download([file])

        try assertPlaced()
        XCTAssertEqual(server.requests.map(\.range), ["bytes=\(half)-"])
    }

    func testStalledResponseTimesOutAndResumes() async throws {
        server.plan = [.stallAfter(half)]

        try await downloader(stallTimeout: 1).download([file])

        try assertPlaced()
        XCTAssertEqual(server.requests.map(\.range).last, "bytes=\(half)-")
    }

    func testServerThatNeverAnswersHitsTheConnectTimeout() async throws {
        server.plan = [.silent]

        try await downloader(connectTimeout: 1, stallTimeout: 30).download([file])

        try assertPlaced()
        XCTAssertEqual(server.requests.count, 2)
    }

    func testServerThatIgnoresTheRangeStartsAgain() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.prefix(half).write(to: file.partial)
        server.supportsRange = false

        try await downloader().download([file])

        try assertPlaced()
    }

    // MARK: - Checksum

    func testCorruptedDownloadFailsTheChecksumAndIsFetchedAgain() async throws {
        server.plan = [.corrupt]

        try await downloader().download([file])

        try assertPlaced()
        XCTAssertEqual(server.requests.map(\.range), [nil, nil], "the second fetch starts from scratch")
    }

    func testCorruptedFileInPlaceIsFetchedAgain() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var damaged = body
        damaged[10] ^= 0xFF
        try damaged.write(to: file.destination)

        try await downloader().download([file])

        try assertPlaced()
        XCTAssertEqual(server.requests.count, 1)
    }

    func testVerifiedFileInPlaceIsNotFetched() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.write(to: file.destination)

        try await downloader().download([file])

        XCTAssertTrue(server.requests.isEmpty)
    }

    /// RR-620: onboarding downloads a verified file again, from its first byte.
    func testRedownloadFetchesAVerifiedFileInPlaceAgain() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.write(to: file.destination)
        let reported = ProgressLog()

        try await downloader().download([file], redownload: true) { reported.append($0) }

        try assertPlaced()
        XCTAssertEqual(server.requests.map(\.range), [nil])
        XCTAssertEqual(reported.values.first, 0, "progress starts from nothing, not from the old copy")
        XCTAssertEqual(reported.values.last, Int64(body.count))
    }

    /// A download again that fails leaves the copy in place untouched.
    func testFailedRedownloadKeepsTheFileInPlace() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.write(to: file.destination)
        server.plan = [.corrupt, .corrupt, .corrupt]

        do {
            try await downloader().download([file], redownload: true)
            XCTFail("a checksum that never matches fails")
        } catch {}

        XCTAssertEqual(try Data(contentsOf: file.destination), body)
    }

    func testChecksumThatNeverMatchesFailsWithoutPlacingAnything() async throws {
        server.plan = [.corrupt, .corrupt, .corrupt]

        do {
            try await downloader().download([file])
            XCTFail("expected a checksum failure")
        } catch {
            XCTAssertEqual(error as? RelayDownloadError, .checksumMismatch("model.bin"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.partial.path))
    }

    // MARK: - Disk space

    func testDiskShortfallStopsBeforeDownloadingAndStatesTheSizes() async throws {
        do {
            try await downloader(capacity: 1_000).download([file])
            XCTFail("expected a disk shortfall")
        } catch {
            XCTAssertEqual(
                error as? RelayDownloadError,
                .insufficientDisk(needed: Int64(body.count), available: 1_000)
            )
            let message = error.localizedDescription
            XCTAssertTrue(message.contains(RelayDownloadError.size(Int64(body.count))), message)
            XCTAssertTrue(message.contains(RelayDownloadError.size(1_000)), message)
        }
        XCTAssertTrue(server.requests.isEmpty, "nothing is fetched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testDiskCheckCountsBytesAlreadyDownloaded() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.prefix(half).write(to: file.partial)

        try await downloader(capacity: Int64(body.count - half)).download([file])

        try assertPlaced()
    }

    // MARK: - Proxy and errors

    func testDownloadsUseTheSystemProxySettings() {
        let configuration = RelayDownloader.sessionConfiguration()
        XCTAssertNil(configuration.connectionProxyDictionary, "nil means the proxy set in System Settings")
        XCTAssertNil(configuration.urlCache)
    }

    func testProxySettingsCarryTheRequest() async throws {
        let configuration = RelayDownloader.sessionConfiguration()
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: server.port,
        ]
        let proxied = RelayDownloadFile(
            name: file.name,
            url: URL(string: "http://models.relay.invalid/model.bin")!,
            destination: file.destination,
            size: file.size,
            sha256: file.sha256
        )

        try await downloader(configuration: configuration).download([proxied])

        try assertPlaced()
        XCTAssertEqual(server.requests.first?.target, "http://models.relay.invalid/model.bin")
    }

    func testMissingFileIsNotRetried() async throws {
        server.plan = [.status(404)]

        do {
            try await downloader().download([file])
            XCTFail("expected a server refusal")
        } catch {
            XCTAssertEqual(error as? RelayDownloadError, .server("model.bin", status: 404))
        }
        XCTAssertEqual(server.requests.count, 1)
    }

    // MARK: - RR-571: the cause setup reports

    private func setupFailure(_ downloader: RelayDownloader, _ files: [RelayDownloadFile]? = nil) async -> SetupFailure? {
        do {
            try await downloader.download(files ?? [file])
            return nil
        } catch {
            return SetupFailure(voiceModelDownload: error)
        }
    }

    func testEachDownloadFailureNamesTheVoiceModelAndItsCause() async throws {
        server.plan = [.status(407)]
        let proxy = await setupFailure(downloader())
        XCTAssertEqual(proxy, SetupFailure(item: .voiceModel, reason: .proxyBlocked))

        server.plan = Array(repeating: .status(503), count: 8)
        let server503 = await setupFailure(downloader())
        XCTAssertEqual(server503, SetupFailure(item: .voiceModel, reason: .serverUnavailable))

        server.plan = [.corrupt, .corrupt]
        let damaged = await setupFailure(downloader())
        XCTAssertEqual(damaged, SetupFailure(item: .voiceModel, reason: .checksumMismatch))

        let full = await setupFailure(downloader(capacity: 1_000))
        XCTAssertEqual(full, SetupFailure(item: .voiceModel, reason: .diskFull))

        server.stop()
        let offline = await setupFailure(downloader())
        XCTAssertEqual(offline, SetupFailure(item: .voiceModel, reason: .noNetwork))
    }

    func testUnwritableFolderIsAPermissionFailureWithoutAnyRequest() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        let nested = RelayDownloadFile(
            name: file.name, url: file.url,
            destination: directory.appendingPathComponent("kokoro/model.bin"),
            size: file.size, sha256: file.sha256
        )

        let missingFolder = await setupFailure(downloader(), [nested])
        let readOnlyFolder = await setupFailure(downloader())

        XCTAssertEqual(missingFolder, SetupFailure(item: .voiceModel, reason: .permissionDenied))
        XCTAssertEqual(readOnlyFolder, SetupFailure(item: .voiceModel, reason: .permissionDenied))
        XCTAssertTrue(server.requests.isEmpty, "a folder that can't be written isn't retried as a network failure")
    }

    func testUnderlyingErrorsMapToTheirCause() {
        let cases: [(Error, SetupFailureReason)] = [
            (URLError(.notConnectedToInternet), .noNetwork),
            (URLError(.timedOut), .noNetwork),
            (URLError(.cannotFindHost), .noNetwork),
            (URLError(.serverCertificateUntrusted), .proxyBlocked),
            (URLError(.secureConnectionFailed), .proxyBlocked),
            (NSError(domain: kCFErrorDomainCFNetwork as String, code: 310), .proxyBlocked),
            (NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown, userInfo: [
                NSUnderlyingErrorKey: NSError(domain: kCFErrorDomainCFNetwork as String, code: 306),
            ]), .proxyBlocked),
            (URLError(.badServerResponse), .serverUnavailable),
            (POSIXError(.ENOSPC), .diskFull),
            (CocoaError(.fileWriteOutOfSpace), .diskFull),
            (POSIXError(.EACCES), .permissionDenied),
            (CocoaError(.fileWriteNoPermission), .permissionDenied),
            (RelayDownloadError.server("model.bin", status: 403), .proxyBlocked),
            (RelayDownloadError.server("model.bin", status: 404), .serverUnavailable),
            (RelayDownloadError.network("model.bin", detail: "x"), .noNetwork),
            (RelayDownloadError.network("model.bin", detail: "x", reason: .diskFull), .diskFull),
            (CancellationError(), .unknown),
        ]
        for (error, reason) in cases {
            XCTAssertEqual(SetupFailureReason(downloadError: error), reason, "\(error)")
        }
    }

    func testDiskFullMessageStatesTheSizesAndTheIncident() {
        let error = RelayDownloadError.insufficientDisk(needed: 353_746_785, available: 12_000_000)
        let message = RelaySetupInstaller.failureMessage(
            SetupFailure(voiceModelDownload: error),
            provider: .claude,
            incidentID: "inc-0123456789ab",
            detail: SetupFailure.downloadDetail(error)
        )
        XCTAssertTrue(message.hasPrefix("The voice download stopped: this Mac is out of disk space. It needs "), message)
        XCTAssertTrue(message.contains(RelayDownloadError.size(353_746_785)), message)
        XCTAssertTrue(message.contains(RelayDownloadError.size(12_000_000)), message)
        XCTAssertTrue(message.hasSuffix("Try again picks up where it left off. Incident inc-0123456789ab."), message)
        XCTAssertNil(SetupFailure.downloadDetail(URLError(.timedOut)))
    }

    // MARK: - Voice model and the Getting ready list

    func testKokoroFilesArePinnedToOneRevisionWithChecksums() {
        let files = KokoroVoiceModel.files(in: directory)
        XCTAssertEqual(files.map(\.name), ["kokoro-v1.0.onnx", "voices-v1.0.bin"])
        for file in files {
            XCTAssertEqual(
                file.url.absoluteString,
                "https://huggingface.co/fastrtc/kokoro-onnx/resolve/8d07950c9b6c87ce6809e9bba7bd494336217c2a/\(file.name)"
            )
            XCTAssertEqual(file.sha256.count, 64)
            XCTAssertEqual(file.destination.deletingLastPathComponent().path, directory.path)
        }
        XCTAssertEqual(KokoroVoiceModel.totalBytes, 325_532_387 + 28_214_398)
    }

    func testVoiceModelDownloadFeedsTheReadinessItem() async throws {
        let model = VoiceModelDownload(files: [file], downloader: downloader())
        XCTAssertFalse(model.isInstalled)

        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            DispatchQueue.main.async { model.ensure { continuation.resume(returning: $0) } }
        }

        XCTAssertNoThrow(try result.get())
        XCTAssertTrue(model.isInstalled)
        XCTAssertEqual(model.state, .finished)
        XCTAssertEqual(model.receivedBytes, Int64(body.count))
    }

    /// RR-620: onboarding's voice model download runs again over a model in place.
    func testVoiceModelRedownloadStartsFromNothingAndFinishes() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.write(to: file.destination)
        let model = VoiceModelDownload(files: [file], downloader: downloader())
        XCTAssertTrue(model.isInstalled)

        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                model.ensure(redownload: true) { continuation.resume(returning: $0) }
                XCTAssertEqual(model.state, .downloading(received: 0))
            }
        }

        XCTAssertNoThrow(try result.get())
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(model.state, .finished)
    }

    func testVoiceModelStateReportsBytesAndFailures() {
        XCTAssertEqual(
            SetupReadinessItems.voiceModelState(probed: .missing(nil), download: .idle, totalBytes: 10),
            .missing(nil)
        )
        XCTAssertEqual(
            SetupReadinessItems.voiceModelState(probed: .missing(nil), download: .downloading(received: 0), totalBytes: 2_000_000),
            .installing("Zero KB of 2 MB")
        )
        XCTAssertEqual(
            SetupReadinessItems.voiceModelState(probed: .missing(nil), download: .failed("No space."), totalBytes: 10),
            .failed("No space.")
        )
        XCTAssertEqual(
            SetupReadinessItems.voiceModelState(probed: .missing(nil), download: .finished, totalBytes: 10),
            .ready
        )
    }

    func testGettingReadyListTotalsTheRealSizes() {
        let snapshot = SetupReadinessSnapshot(entries: [
            .init(id: .git, title: "Git", resumeStep: .voiceSetup, state: .ready),
            .init(id: .voiceModel, title: "Voice model", resumeStep: .voiceSetup,
                  state: .installing("1 of 354 MB"),
                  download: SetupItemDownload(receivedBytes: 100_000_000, totalBytes: 353_746_785)),
            .init(id: .speechModel, title: "Speech recognition model", resumeStep: .voiceSetup,
                  state: .missing(nil),
                  download: SetupItemDownload(receivedBytes: 0, totalBytes: 357_123_456)),
        ])

        let overview = SetupDownloadOverview.make(snapshot)

        XCTAssertEqual(overview.rows.map(\.id), [.voiceModel, .speechModel])
        XCTAssertEqual(overview.rows[0].fraction, 100_000_000 / 353_746_785, accuracy: 0.0001)
    }

    func testGettingReadyListKeepsAFinishedItemShownEarlier() {
        let snapshot = SetupReadinessSnapshot(entries: [
            .init(id: .voiceModel, title: "Voice model", resumeStep: .voiceSetup, state: .ready,
                  download: SetupItemDownload(receivedBytes: 0, totalBytes: 2_500_000_000)),
            .init(id: .speechModel, title: "Speech recognition model", resumeStep: .voiceSetup, state: .unknown,
                  download: SetupItemDownload(receivedBytes: 0, totalBytes: 1)),
        ])

        XCTAssertTrue(SetupDownloadOverview.make(snapshot).isEmpty, "ready and unchecked items aren't listed")
        let shown = SetupDownloadOverview.make(snapshot, shown: [.voiceModel])
        XCTAssertEqual(shown.rows.map(\.done), [true])
        XCTAssertEqual(shown.rows.first?.fraction, 1)
        XCTAssertEqual(OnboardingSetupDownloadsView.detail(for: shown.rows[0]), "Done")
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int64] = []

    func append(_ value: Int64) { lock.withLock { storage.append(value) } }
    var values: [Int64] { lock.withLock { storage } }
}

/// A minimal HTTP/1.1 server on the loopback interface. Each request takes
/// the next behaviour from `plan`, then `.normal` once the plan is used up.
final class LocalDownloadServer: @unchecked Sendable {
    enum Behaviour: Equatable {
        case normal
        /// Sends the headers and this many body bytes, then closes.
        case cutAfter(Int)
        /// Sends the headers and this many body bytes, then goes quiet.
        case stallAfter(Int)
        /// Reads the request and never answers.
        case silent
        /// Closes the connection without answering, as when the network is down.
        case refuse
        /// Answers with one byte changed.
        case corrupt
        case status(Int)
    }

    struct Request {
        let target: String
        let range: String?
    }

    private(set) var port: UInt16 = 0
    var plan: [Behaviour] {
        get { lock.withLock { pending } }
        set { lock.withLock { pending = newValue } }
    }
    var supportsRange: Bool {
        get { lock.withLock { ranges } }
        set { lock.withLock { ranges = newValue } }
    }
    var requests: [Request] { lock.withLock { received } }
    var bodyBytesSent: Int { lock.withLock { sent } }

    private let body: Data
    private let listener: NWListener
    private let queue = DispatchQueue(label: "rr570.local-download-server")
    private let lock = NSLock()
    private var pending: [Behaviour] = []
    private var ranges = true
    private var received: [Request] = []
    private var sent = 0
    private var connections: [NWConnection] = []

    init(body: Data) throws {
        self.body = body
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else {
            throw URLError(.cannotConnectToHost)
        }
        self.port = port
    }

    func url(path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(connection, head: String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if !done, error == nil {
                self.read(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let range = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }
            .map { $0.dropFirst("range:".count).trimmingCharacters(in: .whitespaces) }
        let (behaviour, honourRange): (Behaviour, Bool) = lock.withLock {
            received.append(Request(target: target, range: range))
            return (pending.isEmpty ? .normal : pending.removeFirst(), ranges)
        }

        switch behaviour {
        case .refuse:
            connection.cancel()
            return
        case .silent:
            return
        case .status(let code):
            send(connection, head: "HTTP/1.1 \(code) Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                 payload: Data(), close: true)
            return
        default:
            break
        }

        var start = 0
        if honourRange, let range, range.hasPrefix("bytes="),
           let offset = Int(range.dropFirst(6).split(separator: "-").first ?? "") {
            start = offset
        }
        var payload = body.subdata(in: start..<body.count)
        if behaviour == .corrupt, !payload.isEmpty {
            payload[payload.startIndex + payload.count / 2] ^= 0xFF
        }
        let status = start > 0 ? "206 Partial Content" : "200 OK"
        var head = "HTTP/1.1 \(status)\r\nContent-Length: \(payload.count)\r\nAccept-Ranges: bytes\r\nConnection: close\r\n"
        if start > 0 {
            head += "Content-Range: bytes \(start)-\(body.count - 1)/\(body.count)\r\n"
        }
        head += "\r\n"

        switch behaviour {
        case .cutAfter(let count):
            send(connection, head: head, payload: payload.prefix(count), close: true, settle: Self.cutSettle)
        case .stallAfter(let count):
            send(connection, head: head, payload: payload.prefix(count), close: false)
        default:
            send(connection, head: head, payload: payload, close: true)
        }
    }

    /// RR-608: closing the moment the last byte is handed to the network can
    /// let the client see the close before it has taken the bytes still in
    /// flight, and drop them: on CI's macOS 15 a cut at 512 KB left between 0
    /// and 522,799 bytes on disk. A cut waits this long after its last byte, well
    /// inside the downloaders' stall timeouts, so it lands where it was planned.
    static let cutSettle: TimeInterval = 1

    private func send(_ connection: NWConnection, head: String, payload: Data, close: Bool,
                      settle: TimeInterval = 0) {
        lock.withLock { sent += payload.count }
        connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { [queue] _ in
            guard close else { return }
            queue.asyncAfter(deadline: .now() + settle) { connection.cancel() }
        })
    }
}
