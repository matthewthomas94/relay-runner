import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import RelayRemoteProtocol
import UniformTypeIdentifiers
import XCTest
@testable import relay_runner

/// RR-588: what `relay_remote_send_media` accepts, how the outbox keeps it,
/// and how the session-control socket hands it to a phone.
@MainActor
final class RelayRemoteMediaTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = URL(fileURLWithPath: "/tmp/rrm-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("allowed"),
                                                withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var roots: [String] { [RelayRemoteMediaFile.realPath(directory.appendingPathComponent("allowed").path)] }

    private func allowed(_ name: String) throws -> URL {
        let folder = directory.appendingPathComponent("allowed", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name)
    }

    private func prepare(_ url: URL) async throws -> RelayRemoteMediaFile.Prepared {
        try await RelayRemoteMediaFile.prepare(path: url.path, to: directory.appendingPathComponent("staged/\(UUID())"),
                                               roots: roots)
    }

    private func refusal(_ url: URL, file: StaticString = #filePath, line: UInt = #line) async -> String? {
        do {
            _ = try await prepare(url)
            XCTFail("expected a refusal", file: file, line: line)
            return nil
        } catch let refusal as RelayRemoteMediaFile.Refusal {
            return refusal.message
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
            return nil
        }
    }

    // MARK: Fixtures

    private func image(width: Int = 4, height: Int = 3) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func writeImage(_ url: URL, type: UTType, frames: Int = 1, properties: [CFString: Any] = [:]) {
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames, nil)!
        for _ in 0..<frames { CGImageDestinationAddImage(destination, image(), properties as CFDictionary) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private static let gps: [CFString: Any] = [
        kCGImagePropertyGPSLatitude: 33.8688, kCGImagePropertyGPSLatitudeRef: "S",
        kCGImagePropertyGPSLongitude: 151.2093, kCGImagePropertyGPSLongitudeRef: "E",
    ]

    private func hasGPS(_ url: URL) -> Bool {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        return properties[kCGImagePropertyGPSDictionary] != nil
    }

    /// A short H.264 mp4 written with AVAssetWriter.
    private func writeVideo(_ url: URL, frames: Int = 10, fps: Int32 = 10) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 48,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }

    // MARK: What is accepted

    func testAPNGIsPreparedWithItsSizeAndChecksum() async throws {
        let url = try allowed("shot.png")
        writeImage(url, type: .png)
        let prepared = try await prepare(url)
        XCTAssertEqual(prepared.kind, .image)
        XCTAssertEqual(prepared.mime, "image/png")
        XCTAssertEqual(prepared.filename, "shot.png")
        XCTAssertEqual(prepared.width, 4)
        XCTAssertEqual(prepared.height, 3)
        XCTAssertEqual(prepared.byteSize, try RelayRemoteMediaFile.fileSize(prepared.url))
        XCTAssertEqual(prepared.sha256, try RelayRemoteMediaFile.sha256(of: prepared.url))
        XCTAssertEqual(prepared.sha256.count, 64)
    }

    func testAGIFKeepsItsFramesAndIsAGIF() async throws {
        let url = try allowed("loader.gif")
        writeImage(url, type: .gif, frames: 3)
        let prepared = try await prepare(url)
        XCTAssertEqual(prepared.kind, .gif)
        XCTAssertEqual(prepared.mime, "image/gif")
        XCTAssertEqual(try Data(contentsOf: prepared.url), try Data(contentsOf: url), "a GIF is sent unchanged")
    }

    func testAnH264VideoReportsItsSizeAndDuration() async throws {
        let url = try allowed("clip.mp4")
        try await writeVideo(url)
        let prepared = try await prepare(url)
        XCTAssertEqual(prepared.kind, .video)
        XCTAssertEqual(prepared.mime, "video/mp4")
        XCTAssertEqual(prepared.width, 64)
        XCTAssertEqual(prepared.height, 48)
        XCTAssertEqual(Double(prepared.durationMs ?? 0), 1000, accuracy: 150)
    }

    /// GPS is gone from a JPEG that had it; the picture itself survives.
    func testGPSIsRemovedFromAJPEG() async throws {
        let url = try allowed("photo.jpg")
        writeImage(url, type: .jpeg, properties: [kCGImagePropertyGPSDictionary: Self.gps])
        XCTAssertTrue(hasGPS(url), "the fixture carries GPS")
        let prepared = try await prepare(url)
        XCTAssertEqual(prepared.mime, "image/jpeg")
        XCTAssertFalse(hasGPS(prepared.url))
        XCTAssertFalse(String(decoding: try Data(contentsOf: prepared.url), as: UTF8.self).contains("33.8688"))
        XCTAssertEqual(prepared.width, 4)
        XCTAssertTrue(hasGPS(url), "the user's own file is untouched")
    }

    // MARK: What is refused

    func testAnUnsupportedTypeIsRefusedNamingTheSupportedTypes() async throws {
        let url = try allowed("notes.txt")
        try Data("hello".utf8).write(to: url)
        let message = await refusal(url)
        XCTAssertEqual(message, "notes.txt is not a supported type. Send \(RelayRemoteMediaFile.supported).")
        // A name that claims to be a picture does not make one.
        let fake = try allowed("fake.png")
        try Data("not a png".utf8).write(to: fake)
        let named = await refusal(fake)
        XCTAssertTrue(named?.contains("not a supported type") == true)
    }

    func testAnOversizedImageIsRefusedWithItsSize() async throws {
        let url = try allowed("huge.png")
        writeImage(url, type: .png)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(RelayRemoteProtocol.maxMediaImageBytes + 1_048_576))
        try handle.close()
        let message = await refusal(url)
        XCTAssertEqual(message, "huge.png is 21.0 MB; images and GIFs can be at most 20.0 MB.")
    }

    func testAFolderIsRefused() async throws {
        let folder = try allowed("shots")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let message = await refusal(folder)
        XCTAssertEqual(message, "\(folder.path) is a folder; send one file.")
    }

    func testAPathOutsideTheAllowedFoldersIsRefused() async throws {
        let outside = directory.appendingPathComponent("elsewhere.png")
        writeImage(outside, type: .png)
        let message = await refusal(outside)
        XCTAssertEqual(message, "\(outside.path) is outside your home folder and the temporary folders, so it cannot be sent.")
        // Nor through a symlink inside them.
        let link = try allowed("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let linked = await refusal(link)
        XCTAssertTrue(linked?.contains("outside your home folder") == true)
        // A relative path and a missing file are refused too.
        let relative = await refusal(URL(fileURLWithPath: "shot.png", relativeTo: nil))
        XCTAssertNotNil(relative)
        let missing = await refusal(try allowed("missing.png"))
        XCTAssertTrue(missing?.hasPrefix("No file exists") == true)
    }

    func testTheDefaultRootsAreTheHomeAndTemporaryFolders() {
        let roots = RelayRemoteMediaFile.allowedRoots(home: "/Users/someone")
        XCTAssertTrue(roots.contains("/private/tmp"))
        XCTAssertTrue(roots.contains(RelayRemoteMediaFile.realPath(NSTemporaryDirectory())))
        XCTAssertTrue(roots.contains("/Users/someone"))
    }

    // MARK: Outbox

    private func staged(_ outbox: RelayRemoteMediaOutbox, bytes: Int, id: String = UUID().uuidString.lowercased()) throws
        -> (RelayRemoteMediaFile.Prepared, String) {
        let url = outbox.stagingURL(id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data((0..<bytes).map { UInt8($0 % 251) })
        try data.write(to: url)
        return (RelayRemoteMediaFile.Prepared(url: url, kind: .image, mime: "image/png", filename: "a.png",
                                              byteSize: bytes, sha256: try RelayRemoteMediaFile.sha256(of: url),
                                              width: nil, height: nil, durationMs: nil), id)
    }

    func testTheOutboxServesChunksKeepsItemsAcrossRestartsAndExpiresThem() throws {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let folder = directory.appendingPathComponent("media")
        let outbox = RelayRemoteMediaOutbox(directory: folder, now: { now })
        let size = RelayRemoteProtocol.mediaChunkBytes
        let (prepared, id) = try staged(outbox, bytes: size * 2 + 10)
        let header = try outbox.add(prepared, id: id, agent: "george", caption: "Look")
        XCTAssertEqual(header.seq, 1)
        XCTAssertEqual(header.parts, 3)
        XCTAssertEqual(header.agent, "george")
        XCTAssertEqual(outbox.chunk(id, part: 1)?.count, size)
        XCTAssertEqual(outbox.chunk(id, part: 2), Data((size * 2..<size * 2 + 10).map { UInt8($0 % 251) }))
        XCTAssertNil(outbox.chunk(id, part: 3))

        // A restart finds it, and numbers the next item after it.
        let reopened = RelayRemoteMediaOutbox(directory: folder, now: { now })
        XCTAssertEqual(reopened.pending(), [header])
        let (second, secondID) = try staged(reopened, bytes: 5)
        XCTAssertEqual(try reopened.add(second, id: secondID, agent: nil, caption: nil).seq, 2)

        // After a day it is gone.
        now.addTimeInterval(RelayRemoteMediaOutbox.defaultMaxAge + 1)
        XCTAssertEqual(reopened.pending(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.fileURL(id).path))
    }

    func testTheOutboxDropsTheOldestWhenFull() throws {
        let outbox = RelayRemoteMediaOutbox(directory: directory.appendingPathComponent("media"), maxBytes: 100)
        var ids: [String] = []
        for _ in 0..<3 {
            let (prepared, id) = try staged(outbox, bytes: 40)
            _ = try outbox.add(prepared, id: id, agent: nil, caption: nil)
            ids.append(id)
        }
        XCTAssertEqual(outbox.pending().map(\.mediaId), Array(ids.suffix(2)))
        outbox.remove(ids[1])
        XCTAssertEqual(outbox.pending().map(\.mediaId), [ids[2]])
    }

    // MARK: Transfer window

    /// A 100 MB video never puts more than the window of chunks in front of
    /// the phone's speech: without acks only `mediaWindow` chunks go out.
    func testALargeTransferKeepsOnlyTheWindowInFlight() {
        let id = UUID().uuidString.lowercased()
        let parts = Media(seq: 1, mediaId: id, kind: .video, mime: "video/mp4", filename: "a.mp4",
                          byteSize: RelayRemoteProtocol.maxMediaVideoBytes, sha256: String(repeating: "a", count: 64)).parts
        var transfer = RelayRemoteMediaTransfer()
        let window = RelayRemoteProtocol.mediaWindow
        XCTAssertEqual(transfer.receive(MediaAck(mediaId: id, received: false, nextPart: 0), parts: parts), .send(0..<window))
        // A repeated pull sends nothing more until the phone acknowledges.
        XCTAssertEqual(transfer.receive(MediaAck(mediaId: id, received: false, nextPart: 0), parts: parts), .send(window..<window))
        XCTAssertEqual(transfer.inFlight(id), window)
        // Each ack slides the window by one.
        XCTAssertEqual(transfer.receive(MediaAck(mediaId: id, received: false, nextPart: 1), parts: parts),
                       .send(window..<window + 1))
        XCTAssertEqual(transfer.inFlight(id), window)
        // A resume or retry from further back starts again there.
        XCTAssertEqual(transfer.receive(MediaAck(mediaId: id, received: false, nextPart: 0), parts: parts), .send(0..<window))
        // The end of the file bounds the window.
        XCTAssertEqual(transfer.receive(MediaAck(mediaId: id, received: false, nextPart: parts - 1), parts: parts),
                       .send(parts - 1..<parts))
        XCTAssertEqual(transfer.receive(MediaAck(mediaId: id, received: true), parts: parts), .received)
        XCTAssertEqual(transfer.inFlight(id), 0)
        XCTAssertEqual(transfer.receive(MediaAck(mediaId: id, received: false, reason: "checksum_mismatch"), parts: parts),
                       .failed("checksum_mismatch"))
    }

    // MARK: Over the socket

    private func server(media: RelayRemoteMedia) throws -> (RelaySessionControlServer, String) {
        let control = RelaySessionControl(host: RelaySessionControlHost(
            projects: { [] }, snapshot: { .init() }, start: { _, _ in false }, stop: {}, message: { nil }))
        let path = directory.appendingPathComponent("c.sock").path
        let server = RelaySessionControlServer(control: control, media: media, path: path,
                                               bridgePath: directory.appendingPathComponent("b.sock").path,
                                               tickInterval: 0.05)
        try server.start()
        return (server, path)
    }

    private func media(wait: TimeInterval = 5) -> RelayRemoteMedia {
        RelayRemoteMedia(outbox: RelayRemoteMediaOutbox(directory: directory.appendingPathComponent("media")),
                         roots: roots, deliveryWait: wait)
    }

    /// Plays the phone: pulls every part, acks each, and confirms the file.
    private func receiveAll(_ phone: PhoneClient, _ header: Media, from first: Int = 0) async throws -> Data {
        var data = Data()
        phone.send(.mediaAck(MediaAck(mediaId: header.mediaId, received: false, nextPart: first)))
        var expected = first
        while expected < header.parts {
            guard case .mediaChunk(let chunk) = try await phone.next({ if case .mediaChunk = $0 { true } else { false } })
            else { continue }
            XCTAssertEqual(chunk.part, expected)
            XCTAssertEqual(chunk.last, chunk.part == header.parts - 1 ? true : nil)
            data.append(Data(base64Encoded: chunk.data)!)
            expected += 1
            phone.send(.mediaAck(MediaAck(mediaId: header.mediaId, received: false, nextPart: expected)))
        }
        return data
    }

    /// With no phone connected the tool answers `queued`; the item reaches
    /// the phone when it next connects, and leaves the outbox once confirmed.
    func testMediaSentWithNoPhoneIsQueuedAndArrivesWhenThePhoneConnects() async throws {
        let media = media()
        let (server, path) = try server(media: media)
        defer { server.stop() }
        let url = try allowed("shot.png")
        writeImage(url, type: .png, properties: [:])
        let sent = try await media.send(path: url.path, caption: "  The new dividers  ", agent: "george")
        XCTAssertEqual(sent.delivery, .queued)
        XCTAssertEqual(sent.header.caption, "The new dividers")
        XCTAssertEqual(media.outbox.pending().count, 1)

        let phone = try PhoneClient(path: path)
        phone.send(raw: #"{"device_id":"phone-1","type":"identify"}"#)
        guard case .media(let header) = try await phone.next({ if case .media = $0 { true } else { false } }) else {
            return XCTFail("expected media")
        }
        XCTAssertEqual(header, sent.header)
        let data = try await receiveAll(phone, header)
        XCTAssertEqual(data, try Data(contentsOf: media.outbox.fileURL(header.mediaId)))
        phone.send(.mediaAck(MediaAck(mediaId: header.mediaId, received: true)))
        let deadline = Date().addingTimeInterval(5)
        while !media.outbox.pending().isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(media.outbox.pending(), [])
    }

    /// With a phone connected the tool waits for its receipt: `delivered`.
    func testMediaSentToAConnectedPhoneIsDelivered() async throws {
        let media = media()
        let (server, path) = try server(media: media)
        defer { server.stop() }
        let phone = try PhoneClient(path: path)
        phone.send(raw: #"{"device_id":"phone-1","type":"identify"}"#)
        _ = try await phone.next { if case .sessionState = $0 { true } else { false } }
        let url = try allowed("loader.gif")
        writeImage(url, type: .gif, frames: 2)
        let sending = Task.detached { try await media.send(path: url.path, caption: nil, agent: nil) }
        guard case .media(let header) = try await phone.next({ if case .media = $0 { true } else { false } }) else {
            return XCTFail("expected media")
        }
        XCTAssertEqual(header.kind, .gif)
        _ = try await receiveAll(phone, header)
        phone.send(.mediaAck(MediaAck(mediaId: header.mediaId, received: true)))
        let sent = try await sending.value
        XCTAssertEqual(sent.delivery, .delivered)
        XCTAssertEqual(media.outbox.pending(), [])
    }

    /// A transfer cut off mid-way resumes from the first missing chunk on the
    /// next connection instead of starting again.
    func testATransferCutOffResumesFromTheMissingChunk() async throws {
        let media = media()
        let (server, path) = try server(media: media)
        defer { server.stop() }
        let outbox = media.outbox
        let (prepared, id) = try staged(outbox, bytes: RelayRemoteProtocol.mediaChunkBytes * 9 + 100)
        _ = try outbox.add(prepared, id: id, agent: "sky", caption: nil)

        var received = Data()
        do {
            let phone = try PhoneClient(path: path)
            phone.send(raw: #"{"device_id":"phone-1","type":"identify"}"#)
            guard case .media(let header) = try await phone.next({ if case .media = $0 { true } else { false } }) else {
                return XCTFail("expected media")
            }
            phone.send(.mediaAck(MediaAck(mediaId: id, received: false, nextPart: 0)))
            for part in 0..<3 {
                guard case .mediaChunk(let chunk) = try await phone.next({ if case .mediaChunk = $0 { true } else { false } })
                else { return XCTFail() }
                XCTAssertEqual(chunk.part, part)
                received.append(Data(base64Encoded: chunk.data)!)
            }
            XCTAssertEqual(header.parts, 10)
        } // the connection drops here, with chunk 3 sent but never read

        let phone = try PhoneClient(path: path)
        phone.send(raw: #"{"device_id":"phone-1","type":"identify"}"#)
        guard case .media(let header) = try await phone.next({ if case .media = $0 { true } else { false } }) else {
            return XCTFail("expected the item to be offered again")
        }
        received.append(try await receiveAll(phone, header, from: 3))
        XCTAssertEqual(received, try Data(contentsOf: outbox.fileURL(id)))
    }

    func testTheCommandRefusesClearlyAndNeedsAKnownAgent() async throws {
        let media = media()
        let commands = RelayAppCommands(
            host: RelayAppCommandHost(status: { [:] }, navigate: { _ in nil }, config: { AppConfig() }, saveConfig: { _ in },
                                      selectProject: { _ in .failure(.init("no")) }, keepAwakeState: { .off },
                                      toggleKeepAwake: { false }),
            session: RelaySessionControl(host: RelaySessionControlHost(
                projects: { [] }, snapshot: { .init() }, start: { _, _ in false }, stop: {}, message: { nil })),
            remote: RelayRemoteController.shared, media: media)
        let text = try allowed("a.txt")
        try Data("x".utf8).write(to: text)
        let refused = await commands.run("relay_remote_send_media", ["path": text.path])
        XCTAssertEqual(refused.refusal, "a.txt is not a supported type. Send \(RelayRemoteMediaFile.supported).")
        let unknown = await commands.run("relay_remote_send_media", ["path": text.path, "agent": "zed"])
        XCTAssertEqual(unknown.refusal, "Unknown agent 'zed'. Choose Puck, Isabella, George or Sky.")
        let png = try allowed("a.png")
        writeImage(png, type: .png)
        guard case .success(let result) = await commands.run("relay_remote_send_media", ["path": png.path, "agent": "Puck"])
        else { return XCTFail("expected success") }
        XCTAssertEqual(result["status"] as? String, "queued")
        XCTAssertEqual(result["agent"] as? String, "puck")
        XCTAssertEqual(result["kind"] as? String, "image")
    }
}

private extension Result where Success == [String: Any], Failure == RelayAppCommandError {
    var refusal: String? {
        if case .failure(let error) = self { return error.message }
        return nil
    }
}

/// The helper's side of a phone's session-control connection.
private final class PhoneClient {
    private let fd: Int32
    private var buffer = Data()

    init(path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in path.utf8.enumerated() { raw[i] = b }
        }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else { throw POSIXError(.ECONNREFUSED) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    deinit { close(fd) }

    func send(raw line: String) {
        let data = Data((line + "\n").utf8)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
    }

    func send(_ frame: Frame) {
        let data = try! FrameCodec.encode(frame)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
    }

    /// The next frame `matching`, polling so the main actor keeps serving the server.
    @MainActor
    func next(timeout: Double = 5, _ matching: (Frame) -> Bool) async throws -> Frame {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                let frame = try FrameCodec.decode(line)
                if matching(frame) { return frame }
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = read(fd, &chunk, chunk.count)
            if n > 0 { buffer.append(contentsOf: chunk[0..<n]); continue }
            if n == 0 { throw POSIXError(.ECONNRESET) }
            guard Date() < deadline else { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}
