import AppKit
import Foundation
import PDFKit
import RelayRemoteProtocol

/// RR-626: the plain text of what the user gave a new digest, ready to send
/// to the daemon, with a title to suggest for it.
struct DigestSource: Equatable, Sendable {
    var text: String
    var title: String
    /// The length of `text`, after any cut.
    var characterCount: Int
    /// True when the source was longer than `DigestSourceExtractor.characterLimit`
    /// and `text` is only its start.
    var wasCut: Bool
}

/// RR-626: why a source could not be read. `errorDescription` is the
/// sentence the Digests tab shows.
enum DigestSourceError: LocalizedError, Equatable {
    /// Not an `http(s)` link to a public host.
    case invalidLink
    /// The request failed before a response: offline, timeout, DNS.
    case network(String)
    /// 401, 402 or 403: a sign-in or subscription wall.
    case paywalled
    case httpStatus(Int)
    /// The link is neither a web page nor a PDF.
    case unsupportedLinkContent
    case pageTooLarge
    /// The page loaded, but holds less article text than `minimumPageCharacters`.
    case tooLittleText
    /// Nothing but whitespace.
    case empty
    /// The file extension, without the dot.
    case unsupportedFile(String)
    case unreadableFile(String)
    case pdfHasNoText
    case pdfLocked

    var errorDescription: String? {
        switch self {
        case .invalidLink:
            return "That link isn't a public web address."
        case .network(let reason):
            return "Couldn't load the page: \(reason)"
        case .paywalled:
            return "This page needs a sign-in or subscription. Paste its text instead."
        case .httpStatus(let code):
            return "Couldn't load the page: the site answered with error \(code)."
        case .unsupportedLinkContent:
            return "This link isn't a web page or a PDF."
        case .pageTooLarge:
            return "This page is too large to read."
        case .tooLittleText:
            return "This page has too little readable text. Paste its text instead."
        case .empty:
            return "There is no text to read."
        case .unsupportedFile(let ext):
            let name = ext.isEmpty ? "This file type" : ".\(ext) files"
            return "\(name) can't be read. Use a PDF, txt, md, rtf, rtfd, docx or html file."
        case .unreadableFile(let name):
            return "Couldn't read \(name)."
        case .pdfHasNoText:
            return "This PDF has no readable text"
        case .pdfLocked:
            return "This PDF is password protected."
        }
    }
}

/// RR-626: what a link answered with.
struct DigestFetchedPage: Sendable {
    var data: Data
    /// The URL after redirects.
    var url: URL
    var statusCode: Int
    var mimeType: String?
    var textEncodingName: String?
}

/// RR-626: turns a link, pasted text or a file into a `DigestSource`. Every
/// entry point does its work off the main thread.
enum DigestSourceExtractor {
    /// Longer sources are cut to about this many characters.
    static let characterLimit = 100_000
    /// A page with less article text than this is a paywall teaser, an app
    /// shell or an error page.
    static let minimumPageCharacters = 200
    static let titleLimit = 120
    static let maxPageBytes = 8 * 1024 * 1024
    static let timeout: TimeInterval = 20
    static let supportedFileExtensions = ["pdf", "txt", "md", "markdown", "rtf", "rtfd", "docx", "html", "htm"]

    // MARK: Entry points

    /// The article at `link`. `fetch` is replaced in tests.
    static func extract(
        link: URL,
        fetch: @escaping @Sendable (URL) async throws -> DigestFetchedPage = { try await DigestSourceExtractor.fetch($0) }
    ) async throws -> DigestSource {
        let page: DigestFetchedPage
        do {
            page = try await fetch(link)
        } catch let error as DigestSourceError {
            throw error
        } catch {
            throw DigestSourceError.network(error.localizedDescription)
        }
        return try await offMain { try source(from: page) }
    }

    static func extract(pastedText: String) async throws -> DigestSource {
        try await offMain { try source(text: pastedText, title: nil, fallbackTitle: "Pasted text") }
    }

    static func extract(file: URL) async throws -> DigestSource {
        try await offMain { try source(file: file) }
    }

    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated, operation: work).value
    }

    // MARK: Links

    static func source(from page: DigestFetchedPage) throws -> DigestSource {
        if [401, 402, 403].contains(page.statusCode) { throw DigestSourceError.paywalled }
        guard (200..<300).contains(page.statusCode) else { throw DigestSourceError.httpStatus(page.statusCode) }
        let fallback = RelayLinkPreviewPage.siteName(for: page.url) ?? "Untitled"
        let mime = page.mimeType?.lowercased() ?? ""
        if mime == "application/pdf" {
            guard let document = PDFDocument(data: page.data) else { throw DigestSourceError.unsupportedLinkContent }
            return try source(pdf: document, fallbackTitle: fallback)
        }
        guard mime.isEmpty || mime.contains("html") else { throw DigestSourceError.unsupportedLinkContent }
        let html = decode(page.data, encodingName: page.textEncodingName)
        return try source(html: html, baseURL: page.url, fallbackTitle: fallback)
    }

    /// The article in `html`, the page at `baseURL`.
    static func source(html: String, baseURL: URL, fallbackTitle: String) throws -> DigestSource {
        let text = DigestArticleHTML.articleText(in: html)
        guard text.count >= minimumPageCharacters else { throw DigestSourceError.tooLittleText }
        let title = RelayLinkPreviewPage.parse(html: html, baseURL: baseURL).title
        return try source(text: text, title: title, fallbackTitle: fallbackTitle)
    }

    private static func decode(_ data: Data, encodingName: String?) -> String {
        if let encodingName {
            let encoding = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
            if encoding != kCFStringEncodingInvalidId,
               let text = String(data: data, encoding: String.Encoding(
                   rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))) {
                return text
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url.map(WebLinks.isPreviewable) == true ? request : nil
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return URLSession(configuration: configuration)
    }()

    /// GETs `url` as `RelayLinkPreviewFetcher` does: public hosts only, no
    /// cookies, cache or credentials, and no redirect to a private address.
    static func fetch(_ url: URL) async throws -> DigestFetchedPage {
        guard WebLinks.isPreviewable(url), await RelayLinkPreviewFetcher.resolvesPublicly(url) else {
            throw DigestSourceError.invalidLink
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.setValue("text/html,application/xhtml+xml,application/pdf;q=0.9", forHTTPHeaderField: "Accept")
        request.setValue(RelayLinkPreviewFetcher.userAgent, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request, delegate: RedirectGuard())
        guard let http = response as? HTTPURLResponse else { throw DigestSourceError.unsupportedLinkContent }
        guard http.expectedContentLength <= Int64(maxPageBytes) else { throw DigestSourceError.pageTooLarge }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxPageBytes { throw DigestSourceError.pageTooLarge }
        }
        return DigestFetchedPage(data: data, url: http.url ?? url, statusCode: http.statusCode,
                                 mimeType: http.mimeType, textEncodingName: http.textEncodingName)
    }

    // MARK: Files

    static func source(file: URL) throws -> DigestSource {
        let ext = file.pathExtension.lowercased()
        let name = file.lastPathComponent
        let fallback = file.deletingPathExtension().lastPathComponent
        switch ext {
        case "pdf":
            guard let document = PDFDocument(url: file) else { throw DigestSourceError.unreadableFile(name) }
            return try source(pdf: document, fallbackTitle: fallback)
        case "txt", "md", "markdown":
            return try source(text: try string(at: file), title: nil, fallbackTitle: fallback)
        case "html", "htm":
            // Not NSAttributedString: its HTML importer needs the main thread,
            // loads the page's remote resources and keeps the navigation.
            let html = try string(at: file)
            let text = DigestArticleHTML.articleText(in: html)
            let title = RelayLinkPreviewPage.parse(html: html, baseURL: file).title
            return try source(text: text, title: title, fallbackTitle: fallback)
        case "rtf", "rtfd", "docx":
            let type: NSAttributedString.DocumentType = ext == "docx" ? .officeOpenXML : ext == "rtfd" ? .rtfd : .rtf
            var attributes: NSDictionary?
            guard let document = try? NSAttributedString(url: file, options: [.documentType: type],
                                                         documentAttributes: &attributes) else {
                throw DigestSourceError.unreadableFile(name)
            }
            let title = attributes?[NSAttributedString.DocumentAttributeKey.title] as? String
            return try source(text: document.string, title: title, fallbackTitle: fallback)
        default:
            throw DigestSourceError.unsupportedFile(ext)
        }
    }

    private static func string(at file: URL) throws -> String {
        guard let data = try? Data(contentsOf: file) else { throw DigestSourceError.unreadableFile(file.lastPathComponent) }
        if let text = String(data: data, encoding: .utf8) { return text }
        // A byte order mark means UTF-16; anything else is an older 8-bit file.
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]),
           let text = String(data: data, encoding: .utf16) { return text }
        var converted: NSString?
        if NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &converted,
                                   usedLossyConversion: nil) != 0, let converted {
            return converted as String
        }
        return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    private static func source(pdf document: PDFDocument, fallbackTitle: String) throws -> DigestSource {
        if document.isLocked { throw DigestSourceError.pdfLocked }
        let pages = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }
        let text = normalize(pages.joined(separator: "\n\n"))
        guard !text.isEmpty else { throw DigestSourceError.pdfHasNoText }
        let title = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        return try source(text: text, title: title, fallbackTitle: fallbackTitle)
    }

    // MARK: Text

    /// Normalises and cuts `text`. The title is `title`, else the text's
    /// first line or heading, else `fallbackTitle`.
    static func source(text: String, title: String?, fallbackTitle: String) throws -> DigestSource {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { throw DigestSourceError.empty }
        let (cut, wasCut) = self.cut(normalized)
        let given = title.map(titleLine).flatMap { $0.isEmpty ? nil : $0 }
        let first = normalized.prefix { $0 != "\n" }
        let resolved = given ?? [titleLine(String(first)), titleLine(fallbackTitle)].first { !$0.isEmpty } ?? "Untitled"
        return DigestSource(text: cut, title: resolved, characterCount: cut.count, wasCut: wasCut)
    }

    /// Lines trimmed with their inner whitespace collapsed, paragraphs
    /// separated by one blank line, no leading or trailing space.
    static func normalize(_ text: String) -> String {
        var lines: [String] = []
        var blank = false
        text.enumerateLines { line, _ in
            let collapsed = line.split(whereSeparator: { $0.isWhitespace || $0 == "\u{FEFF}" || $0 == "\u{200B}" })
                .joined(separator: " ")
            if collapsed.isEmpty {
                blank = !lines.isEmpty
            } else {
                if blank { lines.append("") }
                blank = false
                lines.append(collapsed)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// `text` whole, or its start up to the last paragraph break before
    /// `limit` (a line break or a space when a paragraph is that long).
    static func cut(_ text: String, limit: Int = characterLimit) -> (text: String, wasCut: Bool) {
        guard let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex), end < text.endIndex
        else { return (text, false) }
        let head = text[..<end]
        let half = text.index(text.startIndex, offsetBy: limit / 2)
        for separator in ["\n\n", "\n", " "] {
            if let range = head.range(of: separator, options: .backwards), range.lowerBound >= half {
                return (String(head[..<range.lowerBound]), true)
            }
        }
        return (String(head), true)
    }

    /// One line without Markdown heading marks, at most `titleLimit` characters.
    static func titleLine(_ text: String) -> String {
        var line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while line.hasPrefix("#") { line.removeFirst() }
        line = line.trimmingCharacters(in: .whitespaces)
        guard line.count > titleLimit else { return line }
        let head = line.prefix(titleLimit - 1)
        let word = head.lastIndex(of: " ").map { head[..<$0] } ?? head
        return String(word) + "…"
    }
}

/// RR-626: a readability pass over a page's HTML. Pure, so it is tested on
/// fixed pages.
enum DigestArticleHTML {
    private enum Token {
        case text(String)
        case open(String)
        case close(String)
    }

    /// Elements whose content is never article text.
    private static let dropped: Set<String> = [
        "head", "script", "style", "noscript", "template", "svg", "nav", "header", "footer", "aside", "form",
        "button", "select", "iframe", "dialog", "menu",
    ]
    /// Elements that end the paragraph before and after them.
    private static let blocks: Set<String> = [
        "p", "div", "section", "article", "main", "body", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li",
        "dl", "dt", "dd", "blockquote", "pre", "table", "tr", "td", "th", "figure", "figcaption", "hr", "br",
    ]
    /// Elements whose content is not markup.
    private static let rawText: Set<String> = ["script", "style", "textarea", "title"]

    /// The page's article as paragraphs separated by blank lines: the
    /// largest `<article>`, else `<main>`, else the body, without navigation,
    /// headers, footers, asides, scripts, styles and forms.
    static func articleText(in html: String) -> String {
        let tokens = self.tokens(in: html)
        let whole = text(of: tokens[...])
        func best(_ name: String) -> String? {
            regions(of: name, in: tokens).map { text(of: tokens[$0]) }.max { $0.count < $1.count }
        }
        let minimum = DigestSourceExtractor.minimumPageCharacters
        let main = best("main").flatMap { $0.count >= minimum ? $0 : nil }
        let page = main ?? whole
        // A teaser card on a listing page is an <article> too; it is not the page.
        if let article = best("article"), article.count >= minimum, article.count * 4 >= page.count { return article }
        return page
    }

    /// The token ranges of every outermost `name` element.
    private static func regions(of name: String, in tokens: [Token]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var depth = 0
        var start = 0
        for (index, token) in tokens.enumerated() {
            switch token {
            case .open(name):
                if depth == 0 { start = index }
                depth += 1
            case .close(name) where depth > 0:
                depth -= 1
                if depth == 0 { result.append(start..<index) }
            default:
                break
            }
        }
        if depth > 0 { result.append(start..<tokens.count) }
        return result
    }

    private static func text(of tokens: ArraySlice<Token>) -> String {
        var paragraphs: [String] = []
        var current = ""
        var skipping: (name: String, depth: Int)?
        func flush() {
            let line = RelayLinkPreviewPage.decodeEntities(current).split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            if !line.isEmpty { paragraphs.append(line) }
            current = ""
        }
        for token in tokens {
            if let skip = skipping {
                switch token {
                case .open(skip.name):
                    skipping = (skip.name, skip.depth + 1)
                case .close(skip.name):
                    skipping = skip.depth > 1 ? (skip.name, skip.depth - 1) : nil
                default:
                    break
                }
                continue
            }
            switch token {
            case .text(let text):
                current += text
            case .open(let name):
                if dropped.contains(name) {
                    flush()
                    skipping = (name, 1)
                } else if blocks.contains(name) {
                    flush()
                }
            case .close(let name):
                if blocks.contains(name) { flush() }
            }
        }
        flush()
        return paragraphs.joined(separator: "\n\n")
    }

    private static func tokens(in html: String) -> [Token] {
        let bytes = Array(html.utf8)
        var tokens: [Token] = []
        var index = 0
        var textStart = 0
        func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7a }
        func isNameByte(_ byte: UInt8) -> Bool { isLetter(byte) || (byte >= 0x30 && byte <= 0x39) || byte == 0x2d }
        /// The first index at or after `from` where `needle` (lowercase ASCII) starts.
        func find(_ needle: [UInt8], from: Int) -> Int? {
            guard bytes.count >= needle.count, from <= bytes.count - needle.count else { return nil }
            var at = from
            while at <= bytes.count - needle.count {
                var matched = true
                for (offset, wanted) in needle.enumerated() {
                    let byte = bytes[at + offset]
                    if byte != wanted && !(isLetter(byte) && (byte | 0x20) == wanted) {
                        matched = false
                        break
                    }
                }
                if matched { return at }
                at += 1
            }
            return nil
        }
        func emitText(upTo end: Int) {
            if end > textStart { tokens.append(.text(String(decoding: bytes[textStart..<end], as: UTF8.self))) }
        }
        /// The index after the `>` that ends the tag starting before `from`, quotes respected.
        func tagEnd(from: Int) -> Int {
            var at = from
            var quote: UInt8?
            while at < bytes.count {
                let byte = bytes[at]
                if let open = quote {
                    if byte == open { quote = nil }
                } else if byte == 0x22 || byte == 0x27 {
                    quote = byte
                } else if byte == 0x3e {
                    return at + 1
                }
                at += 1
            }
            return bytes.count
        }
        while index < bytes.count {
            guard bytes[index] == 0x3c, index + 1 < bytes.count else {
                index += 1
                continue
            }
            let next = bytes[index + 1]
            if next == 0x21 || next == 0x3f {
                // A comment, doctype, CDATA or processing instruction.
                emitText(upTo: index)
                if bytes[index...].starts(with: Array("<!--".utf8)) {
                    index = find(Array("-->".utf8), from: index + 4).map { $0 + 3 } ?? bytes.count
                } else {
                    index = tagEnd(from: index + 2)
                }
                textStart = index
            } else if next == 0x2f || isLetter(next) {
                let closing = next == 0x2f
                let nameStart = index + (closing ? 2 : 1)
                var nameEnd = nameStart
                while nameEnd < bytes.count, isNameByte(bytes[nameEnd]) { nameEnd += 1 }
                guard nameEnd > nameStart else {
                    index += 1
                    continue
                }
                emitText(upTo: index)
                let name = String(decoding: bytes[nameStart..<nameEnd], as: UTF8.self).lowercased()
                index = tagEnd(from: nameEnd)
                tokens.append(closing ? .close(name) : .open(name))
                if !closing, rawText.contains(name) {
                    let end = find(Array("</\(name)".utf8), from: index) ?? bytes.count
                    textStart = index
                    emitText(upTo: end)
                    index = end
                }
                textStart = index
            } else {
                index += 1
            }
        }
        emitText(upTo: bytes.count)
        return tokens
    }
}
