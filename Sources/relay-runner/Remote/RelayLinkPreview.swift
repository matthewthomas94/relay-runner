import CoreGraphics
import Foundation
import ImageIO
import RelayRemoteProtocol
import UniformTypeIdentifiers

/// RR-617: what a web page says about itself in its `<head>`: the Open Graph
/// and Twitter card tags, the `<title>` and the icon links. Pure, so it is
/// tested on fixed HTML.
struct RelayLinkPreviewPage: Equatable {
    var title: String?
    var siteName: String?
    /// `og:image`, else `twitter:image`, resolved against the page's URL.
    var imageURL: URL?
    /// The page's icon link, else `/favicon.ico`.
    var iconURL: URL?

    static let titleLimit = 200
    static let siteNameLimit = 80

    /// Reads the tags from `html`, the page served at `baseURL` (after redirects).
    static func parse(html: String, baseURL: URL) -> RelayLinkPreviewPage {
        var meta: [String: String] = [:]
        var icon: String?
        for tag in tags(named: ["meta", "link"], in: html) {
            let attributes = self.attributes(in: tag.body)
            if tag.name == "meta" {
                guard let content = attributes["content"].map(decodeEntities), !content.isEmpty,
                      let key = (attributes["property"] ?? attributes["name"])?.lowercased() else { continue }
                if meta[key] == nil { meta[key] = content }
            } else if let href = attributes["href"], !href.isEmpty {
                let rel = (attributes["rel"] ?? "").lowercased().split(separator: " ")
                if rel.contains("icon") || rel.contains("apple-touch-icon") {
                    // A touch icon is larger, so it wins over a 16 px favicon.
                    if icon == nil || rel.contains("apple-touch-icon") { icon = decodeEntities(href) }
                }
            }
        }
        let title = meta["og:title"] ?? meta["twitter:title"] ?? titleElement(in: html)
        let image = meta["og:image:secure_url"] ?? meta["og:image"] ?? meta["og:image:url"]
            ?? meta["twitter:image"] ?? meta["twitter:image:src"]
        return RelayLinkPreviewPage(
            title: title.map { clean($0, limit: titleLimit) }.flatMap { $0.isEmpty ? nil : $0 },
            siteName: (meta["og:site_name"] ?? meta["application-name"]).map { clean($0, limit: siteNameLimit) }
                .flatMap { $0.isEmpty ? nil : $0 } ?? siteName(for: baseURL),
            imageURL: image.flatMap { resolve($0, against: baseURL) },
            iconURL: icon.flatMap { resolve($0, against: baseURL) } ?? resolve("/favicon.ico", against: baseURL)
        )
    }

    /// `github.com` for `https://www.github.com/...`.
    static func siteName(for url: URL) -> String? {
        guard var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// An absolute `http(s)` URL for `reference` on the page at `base`.
    static func resolve(_ reference: String, against base: URL) -> URL? {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed, relativeTo: base)?.absoluteURL
                ?? trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)
                    .flatMap({ URL(string: $0, relativeTo: base)?.absoluteURL }),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private struct Tag {
        let name: String
        let body: Substring
    }

    /// Every `<meta ...>` and `<link ...>` tag before `</head>`, in order.
    private static func tags(named names: Set<String>, in html: String) -> [Tag] {
        let head = html.range(of: "</head", options: .caseInsensitive).map { html[..<$0.lowerBound] } ?? html[...]
        var result: [Tag] = []
        var rest = head
        while let open = rest.firstIndex(of: "<") {
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: ">") else { break }
            let inside = rest[afterOpen..<close]
            let name = inside.prefix { $0.isLetter }.lowercased()
            if names.contains(name) { result.append(Tag(name: name, body: inside.dropFirst(name.count))) }
            rest = rest[rest.index(after: close)...]
        }
        return result
    }

    /// `name="value"`, `name='value'` and `name=value` pairs, names lowercased.
    private static func attributes(in body: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var index = body.startIndex
        func skipSpaces() {
            while index < body.endIndex, body[index].isWhitespace || body[index] == "/" { index = body.index(after: index) }
        }
        while index < body.endIndex {
            skipSpaces()
            let nameStart = index
            while index < body.endIndex, !body[index].isWhitespace, body[index] != "=", body[index] != "/" {
                index = body.index(after: index)
            }
            let name = body[nameStart..<index].lowercased()
            guard !name.isEmpty else {
                if index < body.endIndex { index = body.index(after: index) }
                continue
            }
            while index < body.endIndex, body[index].isWhitespace { index = body.index(after: index) }
            guard index < body.endIndex, body[index] == "=" else {
                result[name] = result[name] ?? ""
                continue
            }
            index = body.index(after: index)
            while index < body.endIndex, body[index].isWhitespace { index = body.index(after: index) }
            guard index < body.endIndex else { break }
            let value: Substring
            if body[index] == "\"" || body[index] == "'" {
                let quote = body[index]
                let start = body.index(after: index)
                let end = body[start...].firstIndex(of: quote) ?? body.endIndex
                value = body[start..<end]
                index = end < body.endIndex ? body.index(after: end) : end
            } else {
                let start = index
                while index < body.endIndex, !body[index].isWhitespace { index = body.index(after: index) }
                value = body[start..<index]
            }
            if result[name] == nil { result[name] = String(value) }
        }
        return result
    }

    private static func titleElement(in html: String) -> String? {
        guard let open = html.range(of: "<title", options: .caseInsensitive),
              let openEnd = html[open.upperBound...].firstIndex(of: ">"),
              let close = html.range(of: "</title", options: .caseInsensitive, range: openEnd..<html.endIndex)
        else { return nil }
        return decodeEntities(String(html[html.index(after: openEnd)..<close.lowerBound]))
    }

    /// One line, whitespace collapsed, at most `limit` characters.
    private static func clean(_ text: String, limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }

    /// The common named entities and every numeric one.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "#39": "'", "nbsp": " ",
                     "mdash": "—", "ndash": "–", "hellip": "…", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“"]
        var result = ""
        var rest = text[...]
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            let after = rest.index(after: amp)
            guard let semi = rest[after...].prefix(10).firstIndex(of: ";") else {
                result += "&"
                rest = rest[after...]
                continue
            }
            let entity = String(rest[after..<semi])
            if let value = named[entity.lowercased()] {
                result += value
            } else if entity.hasPrefix("#"), let code = entity.lowercased().hasPrefix("#x")
                        ? UInt32(entity.dropFirst(2), radix: 16) : UInt32(entity.dropFirst()),
                      let scalar = Unicode.Scalar(code) {
                result.unicodeScalars.append(scalar)
            } else {
                result += "&" + entity + ";"
            }
            rest = rest[rest.index(after: semi)...]
        }
        return result + rest
    }
}

/// RR-617: a preview image as the phone and the notch show it: JPEG, at most
/// 600 px wide, small enough to travel inline in one `link_preview` frame.
enum RelayLinkPreviewImage {
    static let maxWidth = 600
    /// The longest side of a tall image.
    static let maxHeight = 1200

    struct Encoded: Equatable {
        let jpeg: Data
        let width: Int
        let height: Int
    }

    /// Decodes `data` (any format ImageIO reads, favicons included), draws it
    /// over the dark card colour so transparency stays dark, and encodes it as
    /// JPEG under `maxBytes`, lowering quality and then size until it fits.
    static func encode(_ data: Data, maxBytes: Int = RelayRemoteProtocol.maxLinkPreviewImageBytes) -> Encoded? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        // An .ico holds several sizes; the largest reads best.
        let index = (0..<count).max { pixels(source, $0) < pixels(source, $1) } ?? 0
        guard let image = CGImageSourceCreateImageAtIndex(source, index, nil), image.width > 0, image.height > 0
        else { return nil }
        var scale = min(1, Double(maxWidth) / Double(image.width), Double(maxHeight) / Double(image.height))
        for _ in 0..<4 {
            let width = max(1, Int((Double(image.width) * scale).rounded()))
            let height = max(1, Int((Double(image.height) * scale).rounded()))
            guard let drawn = draw(image, width: width, height: height) else { return nil }
            for quality in [0.78, 0.62, 0.48, 0.36] {
                if let jpeg = jpeg(drawn, quality: quality), jpeg.count <= maxBytes {
                    return Encoded(jpeg: jpeg, width: width, height: height)
                }
            }
            scale *= 0.7
        }
        return nil
    }

    private static func pixels(_ source: CGImageSource, _ index: Int) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        return (properties?[kCGImagePropertyPixelWidth] as? Int ?? 0) * (properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    private static func draw(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // GraphicalTheme.neutral3, the card's own fill.
        context.setFillColor(CGColor(srgbRed: 0x17 / 255, green: 0x1a / 255, blue: 0x1e / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// RR-617: fetches a page's preview on the Mac. Only `WebLinks.isPreviewable`
/// links whose name resolves to public addresses are fetched; a redirect to
/// a private name or address is not followed. No cookies, no cache, no
/// credentials, and nothing about the user is sent.
enum RelayLinkPreviewFetcher {
    static let maxPageBytes = 768 * 1024
    static let maxImageBytes = 5 * 1024 * 1024
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = RelayLinkPreviews.timeout
        configuration.timeoutIntervalForResource = RelayLinkPreviews.timeout
        return URLSession(configuration: configuration)
    }()

    /// The preview of `url`, or `url` alone when it has nothing to show.
    static func fetch(_ url: URL) async -> LinkPreview {
        let plain = LinkPreview(url: url.absoluteString)
        guard WebLinks.isPreviewable(url), await resolvesPublicly(url),
              let (body, finalURL) = await get(url, accept: "text/html,application/xhtml+xml", limit: maxPageBytes,
                                               stopAtHeadEnd: true) else { return plain }
        let page = RelayLinkPreviewPage.parse(html: String(decoding: body, as: UTF8.self), baseURL: finalURL)
        var preview = plain
        preview.title = page.title
        preview.siteName = page.siteName
        for candidate in [page.imageURL, page.iconURL].compactMap({ $0 }) {
            guard !Task.isCancelled else { break }
            guard WebLinks.isPreviewable(candidate), await resolvesPublicly(candidate),
                  let (data, _) = await get(candidate, accept: "image/*", limit: maxImageBytes, stopAtHeadEnd: false),
                  let image = RelayLinkPreviewImage.encode(data) else { continue }
            preview.image = image.jpeg.base64EncodedString()
            preview.imageWidth = image.width
            preview.imageHeight = image.height
            break
        }
        return preview.title == nil ? plain : preview
    }

    /// True when every address `url`'s host resolves to is public.
    static func resolvesPublicly(_ url: URL) async -> Bool {
        guard let host = url.host, !host.isEmpty else { return false }
        if let isPublic = WebLinks.isPublicAddress(host) { return isPublic }
        return await Task.detached(priority: .utility) { () -> Bool in
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            var list: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return false }
            defer { freeaddrinfo(list) }
            var any = false
            var cursor: UnsafeMutablePointer<addrinfo>? = first
            while let entry = cursor {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard let address = entry.pointee.ai_addr,
                      getnameinfo(address, entry.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0,
                                  NI_NUMERICHOST) == 0 else { return false }
                // A scoped IPv6 address ends in %interface.
                let text = String(cString: buffer).split(separator: "%").first.map(String.init) ?? ""
                guard WebLinks.isPublicAddress(text) == true else { return false }
                any = true
                cursor = entry.pointee.ai_next
            }
            return any
        }.value
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url.map(WebLinks.isPreviewable) == true ? request : nil
        }
    }

    /// The body of a successful GET, at most `limit` bytes, and the URL it
    /// came from. A page stops at `</head>`: the tags are all before it.
    private static func get(_ url: URL, accept: String, limit: Int, stopAtHeadEnd: Bool) async -> (Data, URL)? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: RelayLinkPreviews.timeout)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (bytes, response) = try? await session.bytes(for: request, delegate: RedirectGuard()),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.expectedContentLength <= Int64(limit) else { return nil }
        var data = Data()
        data.reserveCapacity(min(limit, 64 * 1024))
        let headEnd = Data("</head".utf8)
        var checked = 0
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > limit { return stopAtHeadEnd ? (data, http.url ?? url) : nil }
                if stopAtHeadEnd, data.count - checked >= 8 * 1024 {
                    let from = max(0, checked - headEnd.count)
                    if data[from...].range(of: headEnd) != nil
                        || data[from...].range(of: Data("</HEAD".utf8)) != nil { break }
                    checked = data.count
                }
            }
        } catch {
            return nil
        }
        return data.isEmpty ? nil : (data, http.url ?? url)
    }
}

/// RR-617: previews by URL, for the phone's `link_preview_request` and the
/// notch's link cards. A preview takes at most `timeout`; one that takes
/// longer, or has nothing to show, is the link alone, which both apps show
/// as a plain row. Previews with something to show are cached by URL;
/// concurrent asks for one URL share one fetch.
actor RelayLinkPreviews {
    static let timeout: TimeInterval = 5
    static let cacheLimit = 300

    private let fetch: @Sendable (URL) async -> LinkPreview
    private let timeout: TimeInterval
    private var cache: [String: LinkPreview] = [:]
    private var order: [String] = []
    private var inFlight: [String: Task<LinkPreview?, Never>] = [:]

    init(timeout: TimeInterval = RelayLinkPreviews.timeout,
         fetch: @escaping @Sendable (URL) async -> LinkPreview = { await RelayLinkPreviewFetcher.fetch($0) }) {
        self.timeout = timeout
        self.fetch = fetch
    }

    static let shared = RelayLinkPreviews()

    func preview(for link: String) async -> LinkPreview {
        guard let url = URL(string: link), WebLinks.isPreviewable(url) else { return LinkPreview(url: link) }
        let key = url.absoluteString
        var result: LinkPreview
        if let cached = cache[key] {
            result = cached
        } else if let running = inFlight[key] {
            result = await running.value ?? LinkPreview(url: link)
        } else {
            let task = Task { [fetch, timeout] in await Self.first(of: { await fetch(url) }, within: timeout) }
            inFlight[key] = task
            result = await task.value ?? LinkPreview(url: link)
            inFlight[key] = nil
            if !result.isPlain { remember(result, as: key) }
        }
        result.url = link
        return result
    }

    /// `work`'s result, or nil once `seconds` pass first; the work is then
    /// cancelled and never waited for, so a stuck lookup cannot hold it.
    static func first(of work: @escaping @Sendable () async -> LinkPreview, within seconds: TimeInterval) async -> LinkPreview? {
        let worker = Task { await work() }
        let once = FirstResult()
        return await withCheckedContinuation { (continuation: CheckedContinuation<LinkPreview?, Never>) in
            once.set(continuation)
            Task { once.resume(await worker.value) }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                worker.cancel()
                once.resume(nil)
            }
        }
    }

    private final class FirstResult: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<LinkPreview?, Never>?

        func set(_ continuation: CheckedContinuation<LinkPreview?, Never>) {
            lock.withLock { self.continuation = continuation }
        }

        func resume(_ value: LinkPreview?) {
            let continuation = lock.withLock { () -> CheckedContinuation<LinkPreview?, Never>? in
                defer { self.continuation = nil }
                return self.continuation
            }
            continuation?.resume(returning: value)
        }
    }

    /// The cached preview of `link`, if there is one.
    func cached(_ link: String) -> LinkPreview? {
        URL(string: link).flatMap { cache[$0.absoluteString] }
    }

    private func remember(_ preview: LinkPreview, as key: String) {
        if cache[key] == nil { order.append(key) }
        cache[key] = preview
        while order.count > Self.cacheLimit { cache[order.removeFirst()] = nil }
    }
}
