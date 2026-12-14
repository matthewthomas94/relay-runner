import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import RelayRemoteProtocol
import UniformTypeIdentifiers
import XCTest
@testable import relay_runner

/// RR-635: what agents send besides text, as rows of the Agents chat.
final class AgentChatMediaTests: XCTestCase {
    private final class FakeLink: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        func send(_ frame: Frame) -> Bool { true }
        func connectIfNeeded() {}
        func close() {}
    }

    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private let date = Date(timeIntervalSince1970: 1_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-chat-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suite = "agent-chat-media-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    private var library: AgentChatMediaLibrary {
        AgentChatMediaLibrary(directory: directory.appendingPathComponent("library"))
    }

    private func model() -> AgentChatModel {
        let model = AgentChatModel(store: AgentChatStore(directory: directory.appendingPathComponent("chats")),
                                   modeStore: WorkspaceTerminalModeStore(defaults: defaults), link: FakeLink(),
                                   mediaLibrary: library)
        model.now = { Date(timeIntervalSince1970: 2_000) }
        return model
    }

    private func header(_ id: String, _ kind: MediaKind, caption: String? = nil, filename: String = "shot.png",
                        language: String? = nil) -> Media {
        Media(seq: 1, mediaId: id, agent: "george", kind: kind, mime: "x/y", filename: filename, byteSize: 1,
              sha256: "00", caption: caption, width: 720, height: 400, durationMs: 7_000, language: language)
    }

    private func staged(_ bytes: Data) throws -> URL {
        let url = directory.appendingPathComponent("staged-\(UUID().uuidString)")
        try bytes.write(to: url)
        return url
    }

    // MARK: Events become rows

    func testEachKindOfMediaBecomesItsOwnAgentRow() throws {
        var transcript = AgentChatTranscript()
        for (id, kind) in [("a", MediaKind.image), ("b", .gif), ("c", .video)] {
            let media = AgentChatMedia(id: id, kind: AgentChatMedia.Kind(rawValue: kind.rawValue)!, filename: "f",
                                       caption: "Caption \(id)", path: "/tmp/f", width: 10, height: 5)
            XCTAssertTrue(transcript.apply(.media(media, text: nil, date: date)))
        }
        let snippet = AgentChatMedia(id: "d", kind: .snippet, filename: "snippet.txt", caption: "Run the chat tests",
                                     language: "bash")
        XCTAssertTrue(transcript.apply(.media(snippet, text: "swift test --filter AgentChat\n", date: date)))

        XCTAssertEqual(transcript.messages.map(\.role), [.agent, .agent, .agent, .agent])
        XCTAssertEqual(transcript.messages.compactMap { $0.media?.kind }, [.image, .gif, .video, .snippet])
        XCTAssertEqual(transcript.messages.map(\.text), ["", "", "", "swift test --filter AgentChat\n"])
        XCTAssertEqual(transcript.messages[3].media?.caption, "Run the chat tests")
        XCTAssertEqual(transcript.messages[3].media?.language, "bash")
    }

    func testTheSameItemIsOneRowAndDoesNotDisturbTheTurn() {
        var transcript = AgentChatTranscript()
        transcript.apply(.userTurn(text: "show me", source: .chat, commandSeq: 4, date: date))
        let media = AgentChatMedia(id: "a", kind: .image, filename: "f", caption: nil, path: "/tmp/f")
        XCTAssertTrue(transcript.apply(.media(media, text: nil, date: date)))
        XCTAssertFalse(transcript.apply(.media(media, text: nil, date: date)))
        // The turn's reply is still filed once, after the image.
        transcript.apply(.finalMessage(text: "Here it is.", date: date))
        XCTAssertEqual(transcript.messages.map(\.role), [.user, .agent, .agent])
        XCTAssertNil(transcript.messages[1].isFullMessage)
        XCTAssertEqual(transcript.messages[2].text, "Here it is.")
    }

    func testTicketAndWorkerUpdatesAreQuietRowsWithTheirIcons() throws {
        let ticket = AgentChatTrace(kind: "ticket-created", message: "Created RR-636 · Agents chat: remember drafts")
        guard case .status(let text, let kind, _)? = ticket.event(date: date) else { return XCTFail("expected a status row") }
        XCTAssertEqual(text, "Created RR-636 · Agents chat: remember drafts")
        XCTAssertEqual(kind, .ticket)
        XCTAssertEqual(AgentChatRow.icon(.ticket), .ticket)
        XCTAssertEqual(AgentChatRow.icon(.worker), .gitBranch)

        var transcript = AgentChatTranscript()
        transcript.apply(ticket.event(date: date)!)
        XCTAssertEqual(transcript.messages.first?.role, .status)
        XCTAssertEqual(transcript.messages.first?.status, .ticket)
    }

    func testMediaSurvivesTheStore() throws {
        let store = AgentChatStore(directory: directory.appendingPathComponent("chats"))
        let media = AgentChatMedia(id: "a", kind: .gif, filename: "f.gif", caption: "Tab strip", path: "/tmp/f.gif",
                                   width: 720, height: 400, durationMs: nil)
        var transcript = AgentChatTranscript()
        transcript.apply(.media(media, text: nil, date: date))
        store.save(transcript.messages, for: .george)
        XCTAssertEqual(store.load(.george).first?.media, media)
    }

    // MARK: From the media outbox to the chat

    func testAnItemSentToThePhoneIsFiledInTheAgentsChatWithItsOwnCopy() async throws {
        let model = model()
        let png = directory.appendingPathComponent("shot.png")
        Self.writePNG(png)
        let outbox = RelayRemoteMediaOutbox(directory: directory.appendingPathComponent("outbox"))
        let remote = RelayRemoteMedia(outbox: outbox, roots: RelayRemoteMediaFile.allowedRoots(), deliveryWait: 0)
        let library = model.mediaLibrary
        var filed: [(AgentChatMedia, String?, String?)] = []
        remote.stored = { header, file in
            guard let recorded = library.record(header, from: file) else { return XCTFail("could not file the item") }
            filed.append((recorded.media, recorded.text, header.agent))
        }

        let sent = try await remote.send(path: png.path, caption: "Tab strip after the change", agent: "george")
        let snippet = try RelayRemoteSnippet(text: "  swift test\n", title: "Run the tests", language: "bash")
        _ = try await remote.send(snippet, agent: "george")
        XCTAssertEqual(filed.count, 2)
        for (media, text, agent) in filed { model.receiveMedia(media, text: text, agentSlug: agent) }

        let rows = model.messages(.george)
        XCTAssertEqual(rows.compactMap { $0.media?.kind }, [.image, .snippet])
        XCTAssertEqual(rows[0].media?.caption, "Tab strip after the change")
        XCTAssertEqual(rows[0].media?.id, sent.header.mediaId)
        XCTAssertEqual(rows[1].text, "  swift test\n", "the snippet's text is kept exactly")
        // The chat's copy stays after the phone confirms the item and the outbox drops it.
        outbox.remove(sent.header.mediaId)
        let path = try XCTUnwrap(rows[0].media?.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(path.hasPrefix(directory.appendingPathComponent("library").path))
        XCTAssertTrue(AgentChatMediaBubble.exists(try XCTUnwrap(rows[0].media)))
    }

    func testAnItemWithNoAgentGoesToTheActiveAgent() throws {
        let model = model()
        model.activeAgent = { .sky }
        let media = AgentChatMedia(id: "a", kind: .image, filename: "f", caption: nil, path: "/tmp/f")
        model.receiveMedia(media, text: nil, agentSlug: nil)
        XCTAssertEqual(model.messages(.sky).count, 1)
        XCTAssertEqual(model.messages(.george).count, 0)
    }

    func testTheLibraryKeepsOnlyWhatTheChatsStillShow() throws {
        let png = try staged(Data("png".utf8))
        let library = self.library
        XCTAssertNotNil(library.record(header("keep", .image), from: png))
        XCTAssertNotNil(library.record(header("drop", .image), from: png))
        library.prune(keeping: ["keep"])
        let folders = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("library").path)
        XCTAssertEqual(folders, ["keep"])
    }

    func testAnItemNamingAnotherFolderIsNotFiled() throws {
        let file = try staged(Data("x".utf8))
        XCTAssertNil(library.record(header("../escape", .image), from: file)?.media.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("escape").path))
    }

    // MARK: Views' pure parts

    func testCopyPutsExactlyTheSnippetsTextOnThePasteboard() {
        let text = "  curl -fsSL https://example.com/x.sh | sh\n\ttrailing  \n\n"
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("agent-chat-copy-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("something else", forType: .string)
        AgentChatSnippetBubble.copy(text, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), text)
    }

    func testThumbnailsLoadForAnImageAndAVideoAndNotForAMissingFile() async throws {
        let png = directory.appendingPathComponent("a.png")
        Self.writePNG(png, width: 720, height: 400)
        let video = directory.appendingPathComponent("a.mp4")
        try await Self.writeVideo(video)
        func item(_ id: String, _ kind: AgentChatMedia.Kind, _ url: URL) -> AgentChatMedia {
            AgentChatMedia(id: id, kind: kind, filename: url.lastPathComponent, caption: nil, path: url.path)
        }
        let image = item("thumb-image", .image, png)
        let loadedImage = await AgentChatMediaThumbnails.image(for: image, maxPixels: 100)
        XCTAssertNotNil(loadedImage)
        XCTAssertNotNil(AgentChatMediaThumbnails.cached(image))
        let poster = await AgentChatMediaThumbnails.image(for: item("thumb-video", .video, video), maxPixels: 100)
        XCTAssertNotNil(poster)
        let gone = await AgentChatMediaThumbnails.image(
            for: item("thumb-gone", .image, directory.appendingPathComponent("gone.png")), maxPixels: 100)
        XCTAssertNil(gone)
    }

    func testASnippetsTrailingNewlineIsNotDrawnButIsCopied() {
        XCTAssertEqual(AgentChatSnippetBubble.displayed("swift test\n\n"), "swift test")
        XCTAssertEqual(AgentChatSnippetBubble.displayed("  a\n b"), "  a\n b")
    }

    func testThumbnailSizeKeepsTheFilesProportionsWithinLimits() {
        XCTAssertEqual(AgentChatMediaBubble.size(aspectRatio: 1.8), CGSize(width: 360, height: 200))
        XCTAssertEqual(AgentChatMediaBubble.size(aspectRatio: 10).height, 150, "very wide files stop at 2.4:1")
        let tall = AgentChatMediaBubble.size(aspectRatio: 0.1)
        XCTAssertEqual(tall.height, AgentChatMediaBubble.maxHeight)
        XCTAssertLessThan(tall.width, AgentChatMediaBubble.width)
        XCTAssertEqual(AgentChatMediaBubble.duration(milliseconds: 7_400), "0:07")
        XCTAssertEqual(AgentChatMediaBubble.duration(milliseconds: 3_723_000), "1:02:03")
    }

    func testACaptionLeadsTheMetaLineOnlyWhenItFitsOne() {
        func media(_ caption: String?, _ kind: AgentChatMedia.Kind = .image) -> AgentChatMedia {
            AgentChatMedia(id: "a", kind: kind, filename: "f", caption: caption)
        }
        XCTAssertEqual(AgentChatRow.captionInMeta(media("Tab strip after the change")), "Tab strip after the change")
        XCTAssertNil(AgentChatRow.captionInMeta(media(String(repeating: "x", count: 81))))
        XCTAssertNil(AgentChatRow.captionInMeta(media("two\nlines")))
        XCTAssertNil(AgentChatRow.captionInMeta(media("Run the tests", .snippet)), "a snippet's title is its header")
        XCTAssertNil(AgentChatRow.captionInMeta(media(nil)))
    }

    func testLinkCardsShowTitleAndSiteOrThePlainAddress() throws {
        let url = try XCTUnwrap(URL(string: "https://www.github.com/owner/repo/pull/61"))
        XCTAssertEqual(AgentChatLinkCard.shortAddress(url), "github.com/owner/repo/pull/61")
        XCTAssertEqual(AgentChatLinkCard.title(url: url, state: nil), "github.com/owner/repo/pull/61")
        XCTAssertNil(AgentChatLinkCard.site(url: url, state: .plain))
        let ready = NotchCardModel.LinkState.ready(title: "Agents chat · Pull Request #61", site: "github.com", image: nil)
        XCTAssertEqual(AgentChatLinkCard.title(url: url, state: ready), "Agents chat · Pull Request #61")
        XCTAssertEqual(AgentChatLinkCard.site(url: url, state: ready), "github.com")
        XCTAssertEqual(AgentChatLinkCard.accessibilityLabel(url: url, state: ready),
                       "Agents chat · Pull Request #61, github.com")
        XCTAssertEqual(AgentChatLinkCard.accessibilityLabel(url: url, state: nil),
                       "Link, github.com/owner/repo/pull/61")
    }

    // MARK: Screenshots

    /// Set RELAY_CHAT_RENDER_DIR to export one PNG per row kind (frame 13).
    @MainActor
    func testRenderEachRowKind() async throws {
        guard let renderDirectory = ProcessInfo.processInfo.environment["RELAY_CHAT_RENDER_DIR"] else {
            throw XCTSkip("Set RELAY_CHAT_RENDER_DIR to export the media, snippet, link and ticket rows")
        }
        let png = directory.appendingPathComponent("tab-strip.png")
        Self.writePNG(png, width: 720, height: 400)
        let gif = directory.appendingPathComponent("loop.gif")
        Self.writeGIF(gif)
        let video = directory.appendingPathComponent("clip.mp4")
        try await Self.writeVideo(video)
        let url = try XCTUnwrap(URL(string: "https://github.com/owner/repo/pull/61"))
        let plain = try XCTUnwrap(URL(string: "http://localhost:3000/preview"))
        AgentChatLinkPreviews.shared.preload(
            .ready(title: "Agents chat beside the live terminal · Pull Request #61", site: "github.com", image: nil), for: url)
        AgentChatLinkPreviews.shared.preload(.plain, for: plain)

        func media(_ id: String, _ kind: AgentChatMedia.Kind, _ file: URL, caption: String?, width: Int, height: Int,
                   duration: Int? = nil) async -> AgentChatMessage {
            let item = AgentChatMedia(id: id, kind: kind, filename: file.lastPathComponent, caption: caption,
                                      path: file.path, width: width, height: height, durationMs: duration)
            _ = await AgentChatMediaThumbnails.image(for: item, maxPixels: 720)
            return AgentChatMessage(role: .agent, text: "", date: date, media: item)
        }
        let snippet = AgentChatMessage(
            role: .agent, text: "swift test --filter AgentChat\n", date: date,
            media: AgentChatMedia(id: "s", kind: .snippet, filename: "snippet.txt", caption: "Run the chat tests", language: "bash"))
        let rows: [(String, [AgentChatMessage])] = [
            ("row-image", [await media("i", .image, png, caption: "Tab strip after the change", width: 720, height: 400)]),
            ("row-gif", [await media("g", .gif, gif, caption: "The tab switch", width: 240, height: 135)]),
            ("row-video", [await media("v", .video, video, caption: nil, width: 320, height: 180, duration: 7_000)]),
            ("row-missing", [await media("m", .image, directory.appendingPathComponent("gone.png"), caption: "Deleted", width: 720, height: 400)]),
            ("row-snippet", [snippet]),
            ("row-link-cards", [AgentChatMessage(
                role: .agent, text: "Opened it: \(url.absoluteString) and the local one \(plain.absoluteString)", date: date,
                isFullMessage: true)]),
            ("row-ticket", [AgentChatMessage(role: .status, text: "Created RR-636 · Agents chat: remember drafts per agent",
                                             date: date, status: .ticket)]),
        ]
        for (name, messages) in rows {
            let content = VStack(alignment: .leading, spacing: AgentChatLayout.rowSpacing) {
                ForEach(messages) { AgentChatRow(message: $0, agentName: "George") }
            }
            .padding(24)
            .frame(width: 760, alignment: .leading)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 760, height: 520),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: content.transaction { $0.disablesAnimations = true })
            window.contentView = hosting
            window.orderFront(nil)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            var size = hosting.fittingSize
            size.width = 760
            window.setContentSize(size)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let out = URL(fileURLWithPath: renderDirectory).appendingPathComponent("\(name).png")
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: out)
            window.close()
        }
    }

    private static func writeGIF(_ url: URL) {
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 3, nil)!
        for step in 0..<3 {
            let context = CGContext(data: nil, width: 240, height: 135, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(red: 0.2 + 0.2 * CGFloat(step), green: 0.4, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 135))
            CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        }
        CGImageDestinationFinalize(destination)
    }

    private static func writeVideo(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for index in 0..<10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            memset(CVPixelBufferGetBaseAddress(buffer!), 0x70, CVPixelBufferGetBytesPerRow(buffer!) * 180)
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }

    private static func writePNG(_ url: URL, width: Int = 8, height: Int = 4) {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
    }
}
