import CoreGraphics
import Foundation
import XCTest
@testable import relay_runner

/// RR-626: the text and title a digest gets from a link, pasted text and
/// each supported file type, the 100k cut, and the errors.
final class DigestSourceExtractorTests: XCTestCase {
    private func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/digests/\(name)")
    }

    private func page(_ name: String, status: Int = 200, mimeType: String? = "text/html") throws -> DigestFetchedPage {
        DigestFetchedPage(data: try Data(contentsOf: fixture(name)), url: URL(string: "https://www.example.com/story")!,
                          statusCode: status, mimeType: mimeType, textEncodingName: "utf-8")
    }

    private func assertThrows<T>(_ expected: DigestSourceError, file: StaticString = #filePath, line: UInt = #line,
                                 _ work: () async throws -> T) async {
        do {
            _ = try await work()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? DigestSourceError, expected, file: file, line: line)
        }
    }

    // MARK: Links

    func testArticlePageKeepsHeadingsAndParagraphsOnly() async throws {
        let page = try page("article.html")
        let source = try await DigestSourceExtractor.extract(link: page.url) { _ in page }
        XCTAssertEqual(source.title, "Why tide pools matter & who lives in them")
        XCTAssertEqual(source.text, """
        Why tide pools matter

        Tide pools form where the sea retreats twice a day and leaves water behind in the rock. They are small, \
        but each one holds a working community of animals and algae.

        A hard place to live

        Everything in a pool has to survive being drowned and then dried. Temperature can swing by ten degrees \
        in an afternoon, and the salt gets stronger as the water evaporates.

        Limpets clamp to the rock to keep their moisture in. Anemones fold shut and wait.

        Crabs hide under weed until the tide returns.

        “A pool is a whole coast in miniature,” one researcher said.
        """)
        XCTAssertEqual(source.characterCount, source.text.count)
        XCTAssertFalse(source.wasCut)
    }

    func testPageWithHeavyNavigationKeepsOnlyTheContent() async throws {
        let page = try page("heavy-nav.html")
        let source = try await DigestSourceExtractor.extract(link: page.url) { _ in page }
        XCTAssertEqual(source.title, "Sourdough starter guide - The Daily Loaf")
        XCTAssertTrue(source.text.hasPrefix("Sourdough starter guide\n\nA starter is flour and water"))
        XCTAssertTrue(source.text.hasSuffix("That is when it is ready to bake with."))
        XCTAssertEqual(source.text.components(separatedBy: "\n\n").count, 4)
        for chrome in ["Recipes", "Log in", "Most read", "Forty loaves", "Categories", "Privacy policy", "Copyright"] {
            XCTAssertFalse(source.text.contains(chrome), chrome)
        }
    }

    func testTheLargestArticleWinsButATeaserCardDoesNot() {
        let filler = String(repeating: "Body sentence number one is here. ", count: 12)
        let comments = "<article><p>Short comment.</p></article>"
        XCTAssertEqual(DigestArticleHTML.articleText(in: "<body><article><p>\(filler)</p></article>\(comments)</body>"),
                       filler.trimmingCharacters(in: .whitespaces))
        let teaser = "<article><p>\(filler)</p></article>"
        let listing = "<body><main>\(teaser)<div><p>\(String(repeating: filler, count: 6))</p></div></main></body>"
        XCTAssertTrue(DigestArticleHTML.articleText(in: listing).count > filler.count * 6)
    }

    func testMalformedMarkupDoesNotLoseOrLeakText() {
        let html = "<p>One < two &amp; three<p title=\"a > b\">Four<script>if (a < b) { x = '</p>' }</script><div>Five"
        XCTAssertEqual(DigestArticleHTML.articleText(in: html), "One < two & three\n\nFour\n\nFive")
    }

    func testPaywallsAndThinPagesFailClearly() async throws {
        let url = URL(string: "https://www.example.com/story")!
        let wall = try page("article.html", status: 403)
        await assertThrows(.paywalled) { try await DigestSourceExtractor.extract(link: url) { _ in wall } }
        let missing = try page("article.html", status: 404)
        await assertThrows(.httpStatus(404)) { try await DigestSourceExtractor.extract(link: url) { _ in missing } }
        let teaser = DigestFetchedPage(
            data: Data("<html><body><article><p>Subscribe to keep reading.</p></article></body></html>".utf8),
            url: url, statusCode: 200, mimeType: "text/html", textEncodingName: nil)
        await assertThrows(.tooLittleText) { try await DigestSourceExtractor.extract(link: url) { _ in teaser } }
        let image = DigestFetchedPage(data: Data([0xff, 0xd8]), url: url, statusCode: 200, mimeType: "image/jpeg",
                                      textEncodingName: nil)
        await assertThrows(.unsupportedLinkContent) { try await DigestSourceExtractor.extract(link: url) { _ in image } }
        XCTAssertEqual(DigestSourceError.tooLittleText.errorDescription,
                       "This page has too little readable text. Paste its text instead.")
    }

    func testNetworkFailureIsReported() async {
        let url = URL(string: "https://www.example.com/story")!
        let offline = URLError(.notConnectedToInternet)
        await assertThrows(.network(offline.localizedDescription)) {
            try await DigestSourceExtractor.extract(link: url) { _ in throw offline }
        }
        XCTAssertEqual(DigestSourceError.network("The request timed out.").errorDescription,
                       "Couldn't load the page: The request timed out.")
    }

    func testPrivateAndNonWebLinksAreRefusedWithoutARequest() async {
        for link in ["http://127.0.0.1:8080/admin", "http://localhost/page", "file:///etc/hosts", "ftp://example.com/a"] {
            await assertThrows(.invalidLink) { try await DigestSourceExtractor.extract(link: URL(string: link)!) }
        }
    }

    func testALinkToAPDFIsReadAsAPDF() async throws {
        let page = try page("report.pdf", mimeType: "application/pdf")
        let source = try await DigestSourceExtractor.extract(link: page.url) { _ in page }
        XCTAssertEqual(source.title, "Quarterly harvest report")
        XCTAssertTrue(source.text.contains("twelve tonnes of apples"))
    }

    // MARK: Pasted text

    func testPastedTextIsNormalisedAndTitledByItsFirstLine() async throws {
        let pasted = "\r\n\r\n  The  long\tgame \r\n\r\n\r\n\r\nFirst paragraph,\u{00A0}line one.  \r\nLine two.\n\n\n   \nSecond paragraph.\n\n"
        let source = try await DigestSourceExtractor.extract(pastedText: pasted)
        XCTAssertEqual(source.title, "The long game")
        XCTAssertEqual(source.text, "The long game\n\nFirst paragraph, line one.\nLine two.\n\nSecond paragraph.")
        XCTAssertEqual(source.characterCount, source.text.count)
        XCTAssertFalse(source.wasCut)
    }

    func testALongFirstLineIsShortenedAtAWordForTheTitle() async throws {
        let line = String(repeating: "word ", count: 60)
        let source = try await DigestSourceExtractor.extract(pastedText: line)
        XCTAssertTrue(source.title.hasSuffix("word…"))
        XCTAssertLessThanOrEqual(source.title.count, DigestSourceExtractor.titleLimit)
    }

    func testEmptyPastedTextFails() async {
        await assertThrows(.empty) { try await DigestSourceExtractor.extract(pastedText: " \n\t\n ") }
        XCTAssertEqual(DigestSourceError.empty.errorDescription, "There is no text to read.")
    }

    // MARK: Limits

    func testLongTextIsCutAtAParagraphBoundaryAndFlagged() async throws {
        let paragraph = String(repeating: "Sentence of filler text. ", count: 40).trimmingCharacters(in: .whitespaces)
        let pasted = Array(repeating: paragraph, count: 150).joined(separator: "\n\n")
        XCTAssertGreaterThan(pasted.count, DigestSourceExtractor.characterLimit)
        let source = try await DigestSourceExtractor.extract(pastedText: pasted)
        XCTAssertTrue(source.wasCut)
        XCTAssertEqual(source.characterCount, source.text.count)
        XCTAssertLessThanOrEqual(source.characterCount, DigestSourceExtractor.characterLimit)
        XCTAssertGreaterThan(source.characterCount, DigestSourceExtractor.characterLimit - paragraph.count - 2)
        XCTAssertTrue(source.text.hasSuffix("filler text."))
        XCTAssertTrue(source.text.components(separatedBy: "\n\n").allSatisfy { $0 == paragraph })
    }

    func testTextWithoutParagraphsIsCutAtAWord() {
        let cut = DigestSourceExtractor.cut(String(repeating: "abcde ", count: 100), limit: 100)
        XCTAssertTrue(cut.wasCut)
        XCTAssertEqual(cut.text.count, 95)
        XCTAssertTrue(cut.text.hasSuffix("abcde"))
        XCTAssertEqual(DigestSourceExtractor.cut("short", limit: 100).wasCut, false)
    }

    // MARK: Files

    func testPDF() async throws {
        let source = try await DigestSourceExtractor.extract(file: fixture("report.pdf"))
        XCTAssertEqual(source.title, "Quarterly harvest report")
        XCTAssertEqual(source.text, """
        Quarterly harvest report
        The orchard produced twelve tonnes of apples this quarter, up from nine.

        Pear yields fell slightly after the late frost in April.
        """)
    }

    func testAPDFWithoutATextLayerFails() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rr626-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
        context.endPDFPage()
        context.closePDF()
        await assertThrows(.pdfHasNoText) { try await DigestSourceExtractor.extract(file: url) }
        XCTAssertEqual(DigestSourceError.pdfHasNoText.errorDescription, "This PDF has no readable text")
    }

    func testDocxAndRTF() async throws {
        for name in ["report.docx", "report.rtf"] {
            let source = try await DigestSourceExtractor.extract(file: fixture(name))
            XCTAssertEqual(source.title, "Quarterly harvest report", name)
            XCTAssertEqual(source.text, """
            Quarterly harvest report
            The orchard produced twelve tonnes of apples this quarter, up from nine.
            Pear yields fell slightly after the late frost in April.
            """, name)
        }
    }

    func testMarkdownKeepsItsTextAndIsTitledByItsHeading() async throws {
        let source = try await DigestSourceExtractor.extract(file: fixture("notes.md"))
        XCTAssertEqual(source.title, "Field notes: the autumn count")
        XCTAssertEqual(source.text, """
        # Field notes: the autumn count

        We counted birds at the reservoir on three mornings.

        ## Results

        - Teal: 42
        - Lapwing: 17

        Numbers were lower than last year, probably because of the late warm spell.
        """)
    }

    func testAnHTMLFileIsReadAsAnArticle() async throws {
        let source = try await DigestSourceExtractor.extract(file: fixture("article.html"))
        XCTAssertEqual(source.title, "Why tide pools matter & who lives in them")
        XCTAssertTrue(source.text.hasPrefix("Why tide pools matter\n\nTide pools form"))
        XCTAssertFalse(source.text.contains("Subscribe"))
    }

    func testATextFileInAnOlderEncodingIsRead() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rr626-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        // Windows-1252, then UTF-16 with a byte order mark: neither is UTF-8.
        let encoded = [Data([0x43, 0x61, 0x66, 0xe9] + Array(" notes\nSecond line".utf8)),
                       try XCTUnwrap("Caf\u{e9} notes\nSecond line".data(using: .utf16))]
        for data in encoded {
            try data.write(to: url)
            let source = try await DigestSourceExtractor.extract(file: url)
            XCTAssertEqual(source.title, "Café notes")
            XCTAssertEqual(source.text, "Café notes\nSecond line")
        }
    }

    func testUnsupportedAndMissingFilesFailClearly() async {
        await assertThrows(.unsupportedFile("pages")) {
            try await DigestSourceExtractor.extract(file: URL(fileURLWithPath: "/tmp/essay.pages"))
        }
        XCTAssertEqual(DigestSourceError.unsupportedFile("pages").errorDescription,
                       ".pages files can't be read. Use a PDF, txt, md, rtf, rtfd, docx or html file.")
        await assertThrows(.unreadableFile("missing.docx")) {
            try await DigestSourceExtractor.extract(file: URL(fileURLWithPath: "/tmp/rr626-none/missing.docx"))
        }
        await assertThrows(.unreadableFile("missing.pdf")) {
            try await DigestSourceExtractor.extract(file: URL(fileURLWithPath: "/tmp/rr626-none/missing.pdf"))
        }
    }
}
