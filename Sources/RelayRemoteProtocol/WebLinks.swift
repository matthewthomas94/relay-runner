import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// RR-617: the web links in an agent's reply or snippet, and which of them
/// may have a preview fetched. Shared by the Mac, which fetches previews, and
/// the phone, which asks the Mac only for links that pass `isPreviewable`.
public enum WebLinks {
    /// The most link cards one message shows.
    public static let limit = 3

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// The `http` and `https` links written out in `text`, in order, each
    /// once, at most `limit`. A bare name such as `README.md` is not a link:
    /// only text that spells its scheme counts.
    public static func find(in text: String, limit: Int = WebLinks.limit) -> [URL] {
        guard let detector, !text.isEmpty else { return [] }
        var found: [URL] = []
        var seen: Set<String> = []
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let url = match.url else { continue }
            let written = text[range].lowercased()
            guard written.hasPrefix("http://") || written.hasPrefix("https://"),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false,
                  seen.insert(url.absoluteString).inserted else { continue }
            found.append(url)
            if found.count == limit { break }
        }
        return found
    }

    /// True when a preview may be fetched for `url`: an `http` or `https`
    /// link to a public host. `localhost`, `.local` and other private names,
    /// single-label names, and private, loopback, link-local, shared (CGNAT,
    /// which Tailscale uses) and multicast addresses are refused, as is every
    /// other scheme, `file:` included. The Mac also checks the addresses a
    /// name resolves to before it fetches.
    public static func isPreviewable(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              var host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        if let isPublic = isPublicAddress(host) { return isPublic }
        let privateNames = ["localhost", "local", "internal", "lan", "home.arpa", "intranet", "corp"]
        if privateNames.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return false }
        // A single-label name ("router", "nas") is on the local network.
        return host.contains(".")
    }

    /// Whether `host` is a public address: true or false for an IPv4 or IPv6
    /// literal, nil for a name.
    public static func isPublicAddress(_ host: String) -> Bool? {
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            return isPublicIPv4(UInt32(bigEndian: v4.s_addr))
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            return isPublicIPv6(bytes)
        }
        return nil
    }

    static func isPublicIPv4(_ address: UInt32) -> Bool {
        func within(_ base: UInt32, _ bits: UInt32) -> Bool {
            let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << (32 - bits)
            return address & mask == base & mask
        }
        let blocked: [(UInt32, UInt32)] = [
            (0x0000_0000, 8),   // this network
            (0x0A00_0000, 8),   // 10/8
            (0x6440_0000, 10),  // 100.64/10, shared address space (CGNAT, Tailscale)
            (0x7F00_0000, 8),   // loopback
            (0xA9FE_0000, 16),  // link-local
            (0xAC10_0000, 12),  // 172.16/12
            (0xC000_0000, 24),  // IETF protocol assignments
            (0xC0A8_0000, 16),  // 192.168/16
            (0xC612_0000, 15),  // benchmarking
            (0xE000_0000, 4),   // multicast
            (0xF000_0000, 4),   // reserved and broadcast
        ]
        return !blocked.contains { within($0.0, $0.1) }
    }

    static func isPublicIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        if bytes.allSatisfy({ $0 == 0 }) { return false }                       // ::
        if bytes[0..<15].allSatisfy({ $0 == 0 }), bytes[15] == 1 { return false } // ::1
        if bytes[0] & 0xFE == 0xFC { return false }                             // fc00::/7 unique local
        if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0x80 { return false }           // fe80::/10 link-local
        if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0xC0 { return false }           // fec0::/10 site-local
        if bytes[0] == 0xFF { return false }                                    // multicast
        // IPv4-mapped (::ffff:a.b.c.d) and IPv4-compatible (::a.b.c.d) addresses.
        if bytes[0..<10].allSatisfy({ $0 == 0 }), (bytes[10] == 0xFF && bytes[11] == 0xFF) || (bytes[10] == 0 && bytes[11] == 0) {
            let v4 = bytes[12..<16].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            return isPublicIPv4(v4)
        }
        return true
    }
}

/// RR-617: how a snippet is shown collapsed, on the Mac and the phone alike.
public enum SnippetText {
    /// The first `lines` lines of `text`, for display, and how many more
    /// there are. Any line break counts, `\r\n` included. Copy always uses
    /// the full text, never this.
    public static func collapsed(_ text: String, lines limit: Int) -> (shown: String, hidden: Int) {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard limit > 0, lines.count > limit else { return (text, 0) }
        return (lines.prefix(limit).joined(separator: "\n"), lines.count - limit)
    }
}
