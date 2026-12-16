import CryptoKit
import RelayRemoteProtocol
import XCTest
@testable import RelayRemoteKit

/// RR-617: the phone asks the Mac for link previews, never the site, keeps
/// them across launches, and receives snippets through the media inbox.
@MainActor
final class LinkPreviewTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("lp-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let link = "https://github.com/example/app/pull/61"
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])

    func testTheCacheKeepsPreviewsWithATitleAcrossLaunches() throws {
        let cache = LinkPreviewCache(directory: directory)
        XCTAssertEqual(cache.store(LinkPreview(url: "https://example.com/slow")), .plain)
        guard case .ready(let entry) = cache.store(LinkPreview(url: link, title: "Fix the dividers", siteName: "GitHub",
                                                               image: jpeg.base64EncodedString(), imageWidth: 600,
                                                               imageHeight: 300)) else {
            return XCTFail("expected a ready preview")
        }
        XCTAssertEqual(entry.title, "Fix the dividers")
        XCTAssertEqual(entry.aspectRatio, 2)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(cache.imageURL(entry))), jpeg)

        let relaunched = LinkPreviewCache(directory: directory)
        XCTAssertEqual(relaunched.entries[link], entry)
        XCTAssertNil(relaunched.entries["https://example.com/slow"], "a plain answer is asked for again next time")
        // An image the system cleared drops its entry.
        try FileManager.default.removeItem(at: XCTUnwrap(cache.imageURL(entry)))
        XCTAssertNil(LinkPreviewCache(directory: directory).entries[link])
    }

    /// The chat's `/` and `$` menu: the Mac's list for an agent is asked for
    /// once a channel is up, not again while it is fresh, and kept by agent.
    func testTheSessionAsksTheMacForAnAgentsCommands() async throws {
        let transport = FakeTransport(mac: FakeMac())
        let session = Fixtures.session(transport: transport, clock: TestClock(),
                                       linkPreviewCache: LinkPreviewCache(directory: directory))
        session.requestCommands(agent: "sky")
        session.start()
        await eventually { session.state == .connected }
        let connection = try XCTUnwrap(transport.lastConnection)
        func requests() -> [String] {
            connection.sentFrames.compactMap { if case .commandListRequest(let request) = $0 { return request.agent } else { return nil } }
        }
        XCTAssertEqual(requests(), [], "not asked while no channel was up")
        session.requestCommands(agent: "sky")
        session.requestCommands(agent: "sky")
        session.requestCommands(agent: "puck")
        await eventually { requests() == ["sky", "puck"] }
        connection.deliver(.commandList(CommandList(agent: "sky", commands: [
            CommandEntry(trigger: "/", name: "context", detail: "Show context usage"),
        ])))
        await eventually { session.commandLists["sky"]?.first?.name == "context" }
        XCTAssertNil(session.commandLists["puck"])
        session.stop()
    }

    func testTheSessionAsksTheMacOnceAndNeverForAPrivateLink() async throws {
        let transport = FakeTransport(mac: FakeMac())
        let session = Fixtures.session(transport: transport, clock: TestClock(),
                                       linkPreviewCache: LinkPreviewCache(directory: directory))
        // Asked before the channel is up: it waits, and the card shows the plain row.
        session.requestLinkPreview(URL(string: link)!)
        XCTAssertEqual(session.linkPreviews[link], .loading)
        session.requestLinkPreview(URL(string: "http://localhost:3000/trails")!)
        session.requestLinkPreview(URL(string: "http://192.168.1.20/")!)
        XCTAssertEqual(session.linkPreviews["http://localhost:3000/trails"], .plain)
        XCTAssertEqual(session.linkPreviews["http://192.168.1.20/"], .plain)

        session.start()
        await eventually { session.state == .connected }
        let connection = try XCTUnwrap(transport.lastConnection)
        func requests() -> [String] {
            connection.sentFrames.compactMap { if case .linkPreviewRequest(let request) = $0 { return request.url } else { return nil } }
        }
        await eventually { requests() == [link] }
        session.requestLinkPreview(URL(string: link)!)
        XCTAssertEqual(requests(), [link], "asked once")

        connection.deliver(.linkPreview(LinkPreview(url: link, title: "Fix the dividers", siteName: "GitHub",
                                                    image: jpeg.base64EncodedString(), imageWidth: 600, imageHeight: 300)))
        await eventually { if case .ready = session.linkPreviews[link] { true } else { false } }
        guard case .ready(let preview) = session.linkPreviews[link] else { return XCTFail() }
        XCTAssertEqual(preview.siteName, "GitHub")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(session.linkPreviewImageURL(preview))), jpeg)

        // The Mac's plain answer (a timeout there, a page without a title) is a plain row.
        let other = "https://example.com/nothing"
        session.requestLinkPreview(URL(string: other)!)
        await eventually { requests().contains(other) }
        connection.deliver(.linkPreview(LinkPreview(url: other)))
        await eventually { session.linkPreviews[other] == .plain }
        session.stop()
    }

    /// A snippet arrives as a `snippet` media item; its file holds the exact text.
    func testASnippetArrivesThroughTheMediaInbox() async throws {
        let inbox = MediaInbox(directory: directory)
        let text = "#!/bin/zsh\nrm -rf \"$HOME/Library/Caches/Example\" \\\n  && echo \"done ✓\"\r\n"
        let data = Data(text.utf8)
        let header = Media(seq: 4, mediaId: UUID().uuidString.lowercased(), agent: "sky", kind: .snippet,
                           mime: "text/plain; charset=utf-8", filename: "snippet.txt", byteSize: data.count,
                           sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                           caption: "Uninstall command", language: "bash")
        XCTAssertEqual(inbox.receive(header)?.nextPart, 0)
        let ack = inbox.receive(MediaChunk(mediaId: header.mediaId, part: 0, parts: 1, data: data.base64EncodedString(),
                                           last: true))
        XCTAssertEqual(ack?.received, true)
        let item = try XCTUnwrap(inbox.items[header.mediaId])
        XCTAssertEqual(item.header.language, "bash")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(item.fileURL)), data)
        XCTAssertEqual(item.fileURL?.pathExtension, "txt")
    }
}
