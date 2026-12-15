import AppKit
import SwiftUI

/// RR-556: the Markdown an agent's final message uses, as blocks the chat
/// lays out natively. It covers what provider replies contain (headings,
/// lists, quotes, tables, fenced code and inline emphasis, code and links)
/// and shows anything else as the text it is.
enum AgentChatMarkdown {
    enum Block: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list([ListItem])
        case code(language: String?, text: String)
        case quote(String)
        case table(header: [String], rows: [[String]])
        case rule
    }

    struct ListItem: Equatable {
        /// "•" for a bullet, "1." for a numbered item, "☐"/"☑" for a task.
        let marker: String
        /// Nesting depth, from 0.
        let level: Int
        let text: String
    }

    // MARK: Blocks

    static func blocks(_ markdown: String) -> [Block] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [Block] = []
        var paragraph: [String] = []
        var index = 0

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph = []
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let fence = fenceMarker(trimmed) {
                flushParagraph()
                let language = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence), candidate.allSatisfy({ $0 == fence.first }) { break }
                    body.append(lines[index])
                    index += 1
                }
                index += 1 // the closing fence, or the end of an unclosed block
                blocks.append(.code(language: language.isEmpty ? nil : language, text: body.joined(separator: "\n")))
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }
            if let heading = heading(trimmed) {
                flushParagraph()
                blocks.append(heading)
                index += 1
                continue
            }
            if isRule(trimmed) {
                flushParagraph()
                blocks.append(.rule)
                index += 1
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoted: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix(">") else { break }
                    quoted.append(String(candidate.dropFirst()).trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
                continue
            }
            if isTableRow(trimmed), index + 1 < lines.count,
               isTableDivider(lines[index + 1].trimmingCharacters(in: .whitespaces)) {
                flushParagraph()
                let header = tableCells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard isTableRow(candidate) else { break }
                    var cells = tableCells(candidate)
                    // Every row is as wide as the header.
                    if cells.count < header.count {
                        cells += Array(repeating: "", count: header.count - cells.count)
                    }
                    rows.append(Array(cells.prefix(header.count)))
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }
            if listItem(line) != nil {
                flushParagraph()
                var items: [ListItem] = []
                while index < lines.count {
                    if let item = listItem(lines[index]) {
                        items.append(item)
                    } else if !items.isEmpty, isContinuation(lines[index]) {
                        // An indented line carries on the item above it.
                        let last = items.removeLast()
                        let extra = lines[index].trimmingCharacters(in: .whitespaces)
                        items.append(ListItem(marker: last.marker, level: last.level, text: last.text + "\n" + extra))
                    } else {
                        break
                    }
                    index += 1
                }
                blocks.append(.list(items))
                continue
            }
            paragraph.append(trimmed)
            index += 1
        }
        flushParagraph()
        return blocks
    }

    private static func fenceMarker(_ line: String) -> String? {
        for marker in ["```", "~~~"] where line.hasPrefix(marker) { return marker }
        return nil
    }

    private static func heading(_ line: String) -> Block? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // A closing run of hashes is decoration.
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(level: hashes, text: text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func isTableRow(_ line: String) -> Bool {
        line.hasPrefix("|") && line.dropFirst().contains("|")
    }

    private static func isTableDivider(_ line: String) -> Bool {
        guard isTableRow(line) else { return false }
        let cells = tableCells(line)
        return !cells.isEmpty && cells.allSatisfy { cell in
            cell.contains("-") && cell.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    private static func tableCells(_ line: String) -> [String] {
        var body = Substring(line)
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|") { body = body.dropLast() }
        return body.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isContinuation(_ line: String) -> Bool {
        guard let first = line.first, first == " " || first == "\t" else { return false }
        return !line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func listItem(_ line: String) -> ListItem? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let columns = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let body = line.dropFirst(indent.count)
        let level = min(columns / 2, 4)

        if let first = body.first, "-*+".contains(first), body.dropFirst().first == " " {
            let text = body.dropFirst(2).trimmingCharacters(in: .whitespaces)
            for (prefix, marker) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑")] where text.hasPrefix(prefix) {
                return ListItem(marker: marker, level: level, text: String(text.dropFirst(prefix.count)))
            }
            return ListItem(marker: "•", level: level, text: text)
        }
        let digits = body.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let rest = body.dropFirst(digits.count)
        guard let separator = rest.first, separator == "." || separator == ")", rest.dropFirst().first == " " else {
            return nil
        }
        return ListItem(marker: "\(digits).", level: level,
                        text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }

    // MARK: Inline

    /// What inline text links to: web and mail addresses, and files and
    /// folders that exist on this Mac.
    struct LinkContext {
        /// Relative paths are looked up under the session's working folder.
        var baseDirectory: String?
        var fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    }

    /// The faces inline emphasis and code take, at the size of the text they sit in.
    struct InlineStyle {
        var strong: Font
        var emphasis: Font
        var strongEmphasis: Font
        var code: Font

        /// Body text: the app's regular and semibold faces, and the system monospace.
        static let body = InlineStyle(size: GraphicalTheme.textS)

        init(size: CGFloat) {
            strong = AppTypography.font(.sectionHeading, size: size)
            emphasis = AppTypography.font(.body, size: size).italic()
            strongEmphasis = AppTypography.font(.sectionHeading, size: size).italic()
            code = AppTypography.monospacedFont(size: size - 2)
        }
    }

    /// Inline Markdown as attributed text: emphasis, inline code, Markdown
    /// links, bare web and mail addresses, and paths that exist.
    static func inline(_ text: String, context: LinkContext = LinkContext(),
                       style: InlineStyle = .body) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)

        for run in result.runs {
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                styleCode(&result, run.range, style: style)
            } else if intent.contains(.stronglyEmphasized) {
                result[run.range].font = intent.contains(.emphasized) ? style.strongEmphasis : style.strong
            } else if intent.contains(.emphasized) {
                result[run.range].font = style.emphasis
            }
            if run.link != nil {
                result[run.range].underlineStyle = .single
            }
        }
        // Detected on the rendered characters, which no longer hold the
        // Markdown markers; the indices are mapped through character offsets.
        let plain = String(result.characters)
        for match in detectedLinks(in: plain, context: context) {
            let lowerOffset = plain.distance(from: plain.startIndex, to: match.range.lowerBound)
            let upperOffset = plain.distance(from: plain.startIndex, to: match.range.upperBound)
            let lower = result.index(result.startIndex, offsetByCharacters: lowerOffset)
            let upper = result.index(result.startIndex, offsetByCharacters: upperOffset)
            guard result[lower..<upper].runs.allSatisfy({ $0.link == nil }) else { continue }
            result[lower..<upper].link = match.url
            result[lower..<upper].underlineStyle = .single
        }
        return result
    }

    /// Text in backticks: monospaced, lavender, on a lighter fill, so it
    /// stands apart from the words around it.
    static let codeForeground = GraphicalTheme.accent3
    static let codeCornerRadius: CGFloat = 4
    static let codeBackground = GraphicalTheme.neutral5.opacity(0.7)

    private static func styleCode(_ text: inout AttributedString, _ range: Range<AttributedString.Index>,
                                  style: InlineStyle) {
        text[range].font = style.code
        text[range].foregroundColor = codeForeground
        text[range].backgroundColor = codeBackground
    }

    /// The person's own message: only spans in backticks are styled, and
    /// everything else, asterisks and underscores included, stays as typed.
    static func codeSpans(_ text: String, style: InlineStyle = .body) -> AttributedString {
        var result = AttributedString()
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "`"),
              let close = rest[rest.index(after: open)...].firstIndex(of: "`"),
              close > rest.index(after: open),
              !rest[rest.index(after: open)..<close].contains("\n") {
            result += AttributedString(String(rest[..<open]))
            var code = AttributedString(String(rest[rest.index(after: open)..<close]))
            code.inlinePresentationIntent = .code
            styleCode(&code, code.startIndex..<code.endIndex, style: style)
            result += code
            rest = rest[rest.index(after: close)...]
        }
        result += AttributedString(String(rest))
        return result
    }

    /// Inline text as a `Text`. From macOS 15 each code span is padded and
    /// tagged, and `agentChatCodeSpans(_:)` draws its fill as a rounded
    /// rectangle; earlier it keeps the flat run background.
    static func text(_ attributed: AttributedString) -> Text {
        guard #available(macOS 15, *) else { return Text(attributed) }
        var result = Text(verbatim: "")
        var span = 0
        for run in attributed.runs {
            var piece = AttributedString(attributed[run.range])
            guard run.inlinePresentationIntent?.contains(.code) == true else {
                result = Text("\(result)\(Text(piece))")
                continue
            }
            span += 1
            piece.backgroundColor = nil
            let pad = Text(verbatim: AgentChatCodeSpan.padding)
                .font(.system(size: AgentChatCodeSpan.paddingFontSize))
                .customAttribute(AgentChatCodeSpan(id: span, isPadding: true))
            let code = Text(piece).customAttribute(AgentChatCodeSpan(id: span, isPadding: false))
            result = Text("\(result)\(pad)\(code)\(pad)")
        }
        return result
    }

    struct DetectedLink: Equatable {
        let range: Range<String.Index>
        let url: URL
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    /// An absolute, home-relative or folder-qualified path, with an optional
    /// `:line` suffix that is left out of the link's target.
    private static let pathPattern = try? NSRegularExpression(
        pattern: #"(?<![\w/.~-])((?:~|\.{1,2})?/?(?:[\w.@+-]+/)+[\w.@+-]*|~)(?::\d+(?::\d+)?)?"#
    )

    /// Web and mail addresses, then the paths `context` finds on disk.
    static func detectedLinks(in text: String, context: LinkContext) -> [DetectedLink] {
        var links: [DetectedLink] = []
        let whole = NSRange(text.startIndex..., in: text)
        for match in linkDetector?.matches(in: text, range: whole) ?? [] {
            guard let url = match.url, let range = Range(match.range, in: text),
                  ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { continue }
            links.append(DetectedLink(range: range, url: url))
        }
        for match in pathPattern?.matches(in: text, range: whole) ?? [] {
            guard let range = Range(match.range, in: text), let pathRange = Range(match.range(at: 1), in: text),
                  !links.contains(where: { $0.range.overlaps(range) }) else { continue }
            if let url = fileURL(String(text[pathRange]), context: context) {
                links.append(DetectedLink(range: range, url: url))
            } else if range == pathRange, text[pathRange].last == "." {
                // The full stop that ends a sentence is not part of the path.
                let trimmed = pathRange.lowerBound..<text.index(before: pathRange.upperBound)
                if let url = fileURL(String(text[trimmed]), context: context) {
                    links.append(DetectedLink(range: trimmed, url: url))
                }
            }
        }
        return links.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func fileURL(_ path: String, context: LinkContext) -> URL? {
        guard path.count > 1 else { return nil }
        let resolved: String
        if path.hasPrefix("/") {
            resolved = path
        } else if path.hasPrefix("~") {
            resolved = (path as NSString).expandingTildeInPath
        } else if let base = context.baseDirectory {
            resolved = (base as NSString).appendingPathComponent(path)
        } else {
            return nil
        }
        let standardized = (resolved as NSString).standardizingPath
        guard standardized != "/", context.fileExists(standardized) else { return nil }
        return URL(fileURLWithPath: standardized)
    }
}

/// Marks one inline code span in a `Text`, its padding included.
@available(macOS 15, *)
struct AgentChatCodeSpan: TextAttribute {
    let id: Int
    /// The en space either side of the code, inside its fill.
    let isPadding: Bool

    /// An en space at 8 pt: 4 pt between the fill's edge and the code.
    static let padding = "\u{2002}"
    static let paddingFontSize: CGFloat = 8
    /// How far the fill reaches above and below the code's line box.
    static let verticalPadding: CGFloat = 1.5
}

/// Draws each code span's fill as a rounded rectangle behind its text, one
/// per line the span runs across.
@available(macOS 15, *)
struct AgentChatCodeSpanRenderer: TextRenderer {
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            var spans: [Int: (minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat)] = [:]
            for run in line {
                guard let span = run[AgentChatCodeSpan.self] else { continue }
                let bounds = run.typographicBounds.rect
                var box = spans[span.id] ?? (.infinity, -.infinity, .infinity, -.infinity)
                box.minX = min(box.minX, bounds.minX)
                box.maxX = max(box.maxX, bounds.maxX)
                if !span.isPadding {
                    box.minY = min(box.minY, bounds.minY)
                    box.maxY = max(box.maxY, bounds.maxY)
                }
                spans[span.id] = box
            }
            for box in spans.values where box.minY.isFinite {
                let rect = CGRect(x: box.minX, y: box.minY - AgentChatCodeSpan.verticalPadding,
                                  width: box.maxX - box.minX,
                                  height: box.maxY - box.minY + AgentChatCodeSpan.verticalPadding * 2)
                context.fill(
                    RoundedRectangle(cornerRadius: AgentChatMarkdown.codeCornerRadius, style: .continuous)
                        .path(in: rect),
                    with: .color(AgentChatMarkdown.codeBackground))
            }
            for run in line { context.draw(run) }
        }
    }
}

extension View {
    /// Rounded, padded fills behind inline code in the text below. Text with
    /// no backtick skips the custom renderer, which costs on every redraw.
    @ViewBuilder func agentChatCodeSpans(_ text: String) -> some View {
        if text.contains("`"), #available(macOS 15, *) {
            textRenderer(AgentChatCodeSpanRenderer())
        } else {
            self
        }
    }
}
