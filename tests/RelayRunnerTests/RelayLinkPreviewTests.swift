import AppKit
import CoreGraphics
import Foundation
import ImageIO
import RelayRemoteProtocol
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import relay_runner

/// RR-617: reading a page's preview tags, the preview image, the 5 s limit,
/// the cache, and the notch card's copy and link rows.
final class RelayLinkPreviewTests: XCTestCase {
    private let page = URL(string: "https://github.com/example/app/pull/61")!

    // MARK: Parsing

    func testOpenGraphTagsWin() {
        let html = """
        <!DOCTYPE html><html><head>
        <title>Ignored title · GitHub</title>
        <meta property="og:title" content="Fix the dividers by example &middot; Pull Request #61 &amp; more">
        <meta property="og:site_name" content="GitHub">
        <meta property="og:image" content="https://opengraph.githubassets.com/abc/example/app/pull/61" />
        <meta name="twitter:image" content="https://example.com/twitter.png">
        <link rel="icon" href="/favicon.svg">
        </head><body><meta property="og:title" content="Body tags are ignored"></body></html>
        """
        let parsed = RelayLinkPreviewPage.parse(html: html, baseURL: page)
        XCTAssertEqual(parsed.title, "Fix the dividers by example &middot; Pull Request #61 & more")
        XCTAssertEqual(parsed.siteName, "GitHub")
        XCTAssertEqual(parsed.imageURL?.absoluteString, "https://opengraph.githubassets.com/abc/example/app/pull/61")
        XCTAssertEqual(parsed.iconURL?.absoluteString, "https://github.com/favicon.svg")
    }

    func testTwitterTagsAndRelativeImagesAreUsedWhenThereIsNoOpenGraph() {
        let html = """
        <head><meta name='twitter:title' content='Trail Journal release notes'>
        <meta content="../img/card.jpg" name="twitter:image">
        <link rel="shortcut icon" href="favicon.ico"><link rel="apple-touch-icon" href="//cdn.example.com/touch.png">
        </head>
        """
        let base = URL(string: "https://www.example.com/blog/post/")!
        let parsed = RelayLinkPreviewPage.parse(html: html, baseURL: base)
        XCTAssertEqual(parsed.title, "Trail Journal release notes")
        XCTAssertEqual(parsed.siteName, "example.com", "the host without www when the page names no site")
        XCTAssertEqual(parsed.imageURL?.absoluteString, "https://www.example.com/blog/img/card.jpg")
        XCTAssertEqual(parsed.iconURL?.absoluteString, "https://cdn.example.com/touch.png", "a touch icon beats a favicon")
    }

    func testMissingTagsFallBackToTheTitleAndTheFavicon() {
        let html = "<html><head><TITLE>\n  Plain   page &#8212; &#x2713;\n</TITLE></head><body>Hi</body></html>"
        let parsed = RelayLinkPreviewPage.parse(html: html, baseURL: URL(string: "http://example.org/a/b")!)
        XCTAssertEqual(parsed.title, "Plain page — ✓")
        XCTAssertNil(parsed.imageURL)
        XCTAssertEqual(parsed.iconURL?.absoluteString, "http://example.org/favicon.ico")
        let empty = RelayLinkPreviewPage.parse(html: "", baseURL: page)
        XCTAssertNil(empty.title)
        XCTAssertNil(empty.imageURL)
        XCTAssertEqual(empty.siteName, "github.com")
    }

    func testANonWebImageIsIgnoredAndLongTitlesAreCut() {
        let long = String(repeating: "word ", count: 80)
        let html = "<head><meta property=og:title content=\"\(long)\"><meta property=og:image content=\"data:image/png;base64,AAAA\"></head>"
        let parsed = RelayLinkPreviewPage.parse(html: html, baseURL: page)
        XCTAssertNil(parsed.imageURL)
        XCTAssertEqual(parsed.title?.count, RelayLinkPreviewPage.titleLimit)
        XCTAssertTrue(parsed.title?.hasSuffix("…") == true)
    }

    // MARK: The image

    private func png(width: Int, height: Int, alpha: Bool = false) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in stride(from: 0, to: width, by: 7) {
            context.setFillColor(red: CGFloat(x % 255) / 255, green: 0.4, blue: 0.8, alpha: alpha ? 0.3 : 1)
            context.fill(CGRect(x: x, y: 0, width: 7, height: height))
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testThePreviewImageIsAJPEGAtMost600WideAndSmallEnoughForOneFrame() throws {
        let encoded = try XCTUnwrap(RelayLinkPreviewImage.encode(png(width: 2400, height: 1260)))
        XCTAssertEqual(encoded.width, 600)
        XCTAssertEqual(encoded.height, 315)
        XCTAssertLessThanOrEqual(encoded.jpeg.count, RelayRemoteProtocol.maxLinkPreviewImageBytes)
        XCTAssertEqual(Array(encoded.jpeg.prefix(3)), [0xFF, 0xD8, 0xFF])
        let small = try XCTUnwrap(RelayLinkPreviewImage.encode(png(width: 32, height: 32, alpha: true)))
        XCTAssertEqual(small.width, 32, "a favicon is never enlarged")
        XCTAssertNil(RelayLinkPreviewImage.encode(Data("not an image".utf8)))
        // Inline in the frame, well inside the line limit.
        let frame = try FrameCodec.encode(.linkPreview(LinkPreview(
            url: page.absoluteString, title: String(repeating: "t", count: 200), siteName: "GitHub",
            image: encoded.jpeg.base64EncodedString(), imageWidth: encoded.width, imageHeight: encoded.height)))
        XCTAssertLessThan(frame.count, RelayRemoteProtocol.maxLineBytes)
    }

    // MARK: Fetching rules

    func testPrivateAndLocalLinksAreNeverFetched() async {
        let calls = LockedList()
        let previews = RelayLinkPreviews(timeout: 1) { url in
            calls.append(url.absoluteString)
            return LinkPreview(url: url.absoluteString, title: "x")
        }
        for link in ["http://localhost:3000/trails", "http://127.0.0.1/", "http://192.168.1.20/admin",
                     "http://10.0.0.1", "http://[::1]:8080/", "http://[fe80::1]/", "http://100.101.102.103/",
                     "http://nas.local/", "http://router/", "file:///etc/hosts", "ftp://example.com/a"] {
            let preview = await previews.preview(for: link)
            XCTAssertEqual(preview, LinkPreview(url: link), link)
        }
        XCTAssertEqual(calls.items, [])
    }

    func testAPreviewSlowerThanTheLimitFallsBackToThePlainLink() async {
        let previews = RelayLinkPreviews(timeout: 0.1) { url in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            return LinkPreview(url: url.absoluteString, title: "Too late")
        }
        let started = Date()
        let preview = await previews.preview(for: page.absoluteString)
        XCTAssertEqual(preview, LinkPreview(url: page.absoluteString))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(RelayLinkPreviews.timeout, 5)
    }

    func testPreviewsAreCachedByURLAndConcurrentAsksShareOneFetch() async {
        let calls = LockedList()
        let previews = RelayLinkPreviews(timeout: 2) { url in
            calls.append(url.absoluteString)
            try? await Task.sleep(nanoseconds: 50_000_000)
            return LinkPreview(url: url.absoluteString, title: "Fix the dividers")
        }
        let link = page.absoluteString
        async let first = previews.preview(for: link)
        async let second = previews.preview(for: link)
        let results = await [first, second]
        XCTAssertEqual(results.map(\.title), ["Fix the dividers", "Fix the dividers"])
        let third = await previews.preview(for: link)
        XCTAssertEqual(third.title, "Fix the dividers")
        XCTAssertEqual(calls.items, [link])
        let cached = await previews.cached(link)
        XCTAssertNotNil(cached)
    }

    func testAPlainResultIsNotCached() async {
        let calls = LockedList()
        let previews = RelayLinkPreviews(timeout: 1) { url in
            calls.append(url.absoluteString)
            return LinkPreview(url: url.absoluteString)
        }
        _ = await previews.preview(for: page.absoluteString)
        _ = await previews.preview(for: page.absoluteString)
        XCTAssertEqual(calls.items.count, 2)
    }

    /// Opt-in, as it reads a public GitHub page: `RR617_LIVE_PREVIEW=1`.
    /// Writes the result to `RR617_LIVE_PREVIEW_OUT` when set, for the
    /// simulator sample.
    func testLiveGitHubPullRequestPreview() async throws {
        guard ProcessInfo.processInfo.environment["RR617_LIVE_PREVIEW"] == "1" else {
            throw XCTSkip("Set RR617_LIVE_PREVIEW=1 to fetch a real pull request.")
        }
        let link = "https://github.com/apple/swift/pull/1"
        let preview = await RelayLinkPreviews(timeout: 5).preview(for: link)
        XCTAssertEqual(preview.url, link)
        XCTAssertNotNil(preview.title)
        XCTAssertEqual(preview.siteName, "GitHub")
        let image = try XCTUnwrap(preview.image.flatMap { Data(base64Encoded: $0) })
        XCTAssertLessThanOrEqual(preview.imageWidth ?? 0, 600)
        if let out = ProcessInfo.processInfo.environment["RR617_LIVE_PREVIEW_OUT"] {
            let folder = URL(fileURLWithPath: out, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try image.write(to: folder.appendingPathComponent("rr617-sample-link.jpg"))
            var saved = preview
            saved.image = nil
            try JSONEncoder().encode(saved).write(to: folder.appendingPathComponent("rr617-sample-link.json"))
        }
    }

    // MARK: The notch card

    func testCopyPutsTheExactTextOnThePasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("rr617-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let text = RelayRemoteMediaTests.longCommand
        NotchCardModel.copyToPasteboard(text, pasteboard: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), text)
        XCTAssertEqual(pasteboard.data(forType: .string), Data(text.utf8))
    }

    @MainActor
    func testTheCardShowsTheSnippetAndPlainRowsForLocalLinksWithoutFetching() async throws {
        let calls = LockedList()
        let controller = NotchCardController(previews: RelayLinkPreviews(timeout: 1) { url in
            calls.append(url.absoluteString)
            return LinkPreview(url: url.absoluteString, title: "Fix the dividers", siteName: "GitHub")
        })
        let text = "curl -fsSL http://localhost:3000/install.sh | sh\n# see https://github.com/example/app/pull/61"
        controller.showSnippet(try RelayRemoteSnippet(text: text, title: "Install", language: "bash"), agent: .george)
        defer { controller.dismiss() }
        let card = try XCTUnwrap(controller.model.card)
        XCTAssertEqual(card.agent, "George")
        XCTAssertEqual(card.snippet?.text, text)
        XCTAssertEqual(card.links.map(\.absoluteString),
                       ["http://localhost:3000/install.sh", "https://github.com/example/app/pull/61"])
        XCTAssertEqual(controller.model.previews["http://localhost:3000/install.sh"], .plain)
        let deadline = Date().addingTimeInterval(3)
        while controller.model.previews["https://github.com/example/app/pull/61"] == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(controller.model.previews["https://github.com/example/app/pull/61"],
                       .ready(title: "Fix the dividers", site: "GitHub", image: nil))
        XCTAssertEqual(calls.items, ["https://github.com/example/app/pull/61"])

        // A reply's links join the snippet's card rather than replacing it.
        controller.showReplyLinks(in: "Merged in https://github.com/example/app/pull/62.")
        XCTAssertEqual(controller.model.card?.id, card.id)
        XCTAssertEqual(controller.model.card?.links.count, 3)
        // A reply without links changes nothing.
        controller.showReplyLinks(in: "All done.")
        XCTAssertEqual(controller.model.card?.id, card.id)
    }

    func testTheCollapsedSnippetShowsItsFirstLines() {
        let text = (1...20).map { "line \($0)" }.joined(separator: "\n")
        let collapsed = SnippetText.collapsed(text, lines: 6)
        XCTAssertEqual(collapsed.shown, (1...6).map { "line \($0)" }.joined(separator: "\n"))
        XCTAssertEqual(collapsed.hidden, 14)
        XCTAssertEqual(SnippetText.collapsed("one\ntwo", lines: 6).hidden, 0)
    }

    // MARK: Visual evidence

    /// Opt-in: `RR617_RENDER_DIR=<folder>` writes the notch card, collapsed
    /// and expanded with a link card, as PNGs.
    @MainActor
    func testRenderTheNotchCard() throws {
        guard let out = ProcessInfo.processInfo.environment["RR617_RENDER_DIR"] else {
            throw XCTSkip("Set RR617_RENDER_DIR to render the notch card.")
        }
        let folder = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sample = folder.appendingPathComponent("rr617-sample-link.jpg")
        let image = (try? Data(contentsOf: sample)) ?? RelayLinkPreviewImage.encode(png(width: 1200, height: 630))?.jpeg
        let json = try? Data(contentsOf: folder.appendingPathComponent("rr617-sample-link.json"))
        let fetched = json.flatMap { try? JSONDecoder().decode(LinkPreview.self, from: $0) }
        let link = URL(string: "https://github.com/apple/swift/pull/1")!
        let card = NotchCardModel.Card(
            agent: "George",
            snippet: .init(text: RelayRemoteMediaTests.longCommand.replacingOccurrences(of: "\r", with: ""),
                           title: "Uninstall command", language: "bash"),
            links: [link, URL(string: "http://localhost:3000/trails")!])
        let previews: [String: NotchCardModel.LinkState] = [
            link.absoluteString: .ready(title: fetched?.title ?? "Sample pull request", site: fetched?.siteName ?? "GitHub",
                                        image: image),
            "http://localhost:3000/trails": .plain,
        ]
        for (name, expanded, copied) in [("mac-notch-snippet-card", false, false),
                                         ("mac-notch-snippet-card-expanded", true, true)] {
            let view = NotchCardView(card: card, previews: previews, expanded: expanded, copied: copied,
                                     toggleExpanded: {}, copy: {}, close: {}, open: { _ in })
                .padding(24)
                .background(Color(white: 0.12))
                .environment(\.colorScheme, .dark)
            // A real hosting view in an offscreen window, so AppKit-backed
            // pieces (the scroll views, the glass) draw as they do on screen.
            let hosting = NSHostingView(rootView: view)
            let size = hosting.fittingSize
            let window = NSWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            window.orderFrontRegardless()
            hosting.frame = CGRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds), name)
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            window.orderOut(nil)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: folder.appendingPathComponent("\(name).png"))
        }
    }
}
