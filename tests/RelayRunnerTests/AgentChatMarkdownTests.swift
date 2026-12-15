import SwiftUI
import XCTest
@testable import relay_runner

/// RR-556: the Markdown of an agent's final message, as the chat lays it out.
final class AgentChatMarkdownTests: XCTestCase {
    private typealias Block = AgentChatMarkdown.Block
    private typealias Item = AgentChatMarkdown.ListItem

    func testHeadingsParagraphsAndRules() {
        let blocks = AgentChatMarkdown.blocks("""
        # Result
        The build passed
        on the second try.

        ## Next steps ##
        ####### not a heading
        #also not a heading
        ---
        Done.
        """)
        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "Result"),
            .paragraph("The build passed\non the second try."),
            .heading(level: 2, text: "Next steps"),
            .paragraph("####### not a heading\n#also not a heading"),
            .rule,
            .paragraph("Done."),
        ])
        XCTAssertEqual(AgentChatMarkdown.blocks(""), [])
        XCTAssertEqual(AgentChatMarkdown.blocks("plain words"), [.paragraph("plain words")])
    }

    func testLists() {
        let blocks = AgentChatMarkdown.blocks("""
        - first
        - second
          continues here
          - nested
        * star
        1. one
        2) two
        - [ ] open
        - [x] done
        Not a list - just a dash.
        """)
        XCTAssertEqual(blocks, [
            .list([
                Item(marker: "•", level: 0, text: "first"),
                Item(marker: "•", level: 0, text: "second\ncontinues here"),
                Item(marker: "•", level: 1, text: "nested"),
                Item(marker: "•", level: 0, text: "star"),
                Item(marker: "1.", level: 0, text: "one"),
                Item(marker: "2.", level: 0, text: "two"),
                Item(marker: "☐", level: 0, text: "open"),
                Item(marker: "☑", level: 0, text: "done"),
            ]),
            .paragraph("Not a list - just a dash."),
        ])
        XCTAssertEqual(AgentChatMarkdown.blocks("1.5 is a number, and -5 too"), [.paragraph("1.5 is a number, and -5 too")])
    }

    func testCodeBlocksKeepTheirTextExactly() {
        let blocks = AgentChatMarkdown.blocks("""
        Run this:
        ```swift
        let x = 1
          // # not a heading
        - not a list
        ```
        ~~~
        plain
        ~~~
        ```
        never closed
        """)
        XCTAssertEqual(blocks, [
            .paragraph("Run this:"),
            .code(language: "swift", text: "let x = 1\n  // # not a heading\n- not a list"),
            .code(language: nil, text: "plain"),
            .code(language: nil, text: "never closed"),
        ])
    }

    func testQuotesAndTables() {
        let blocks = AgentChatMarkdown.blocks("""
        > quoted line
        > and another

        | File | Change |
        | --- | :---: |
        | `a.swift` | added |
        | b.swift |
        Not | a table
        """)
        XCTAssertEqual(blocks, [
            .quote("quoted line\nand another"),
            .table(header: ["File", "Change"], rows: [["`a.swift`", "added"], ["b.swift", ""]]),
            .paragraph("Not | a table"),
        ])
        XCTAssertEqual(AgentChatMarkdown.blocks("| not | a table |\nwithout a divider"),
                       [.paragraph("| not | a table |\nwithout a divider")])
    }

    // MARK: Inline

    private func runs(_ text: AttributedString) -> [(text: String, intent: InlinePresentationIntent, link: URL?)] {
        text.runs.map { (String(text[$0.range].characters), $0.inlinePresentationIntent ?? [], $0.link) }
    }

    func testInlineEmphasisCodeAndMarkdownLinks() {
        let text = AgentChatMarkdown.inline("**bold** and *italic*, `code()` and [the docs](https://example.com/docs).",
                                            context: .init(fileExists: { _ in false }))
        XCTAssertEqual(String(text.characters), "bold and italic, code() and the docs.")
        let pieces = runs(text)
        XCTAssertTrue(pieces.contains { $0.text == "bold" && $0.intent.contains(.stronglyEmphasized) })
        XCTAssertTrue(pieces.contains { $0.text == "italic" && $0.intent.contains(.emphasized) })
        XCTAssertTrue(pieces.contains { $0.text == "code()" && $0.intent.contains(.code) })
        XCTAssertEqual(pieces.first { $0.text == "the docs" }?.link, URL(string: "https://example.com/docs"))
        // Each emphasised run carries its own face, so a custom font still shows it.
        for run in text.runs where run.inlinePresentationIntent != nil {
            XCTAssertNotNil(run.swiftUI.font, String(text[run.range].characters))
        }
        XCTAssertNotNil(
            text.runs.first { $0.inlinePresentationIntent?.contains(.code) == true }?.swiftUI.backgroundColor)
    }

    /// Backticks stand apart in agents' replies and the person's own messages
    /// alike; a sent message keeps every other character as typed.
    func testBacktickSpansTakeTheCodeFaceInRepliesAndSentMessages() {
        let reply = AgentChatMarkdown.inline("run `swift test` now")
        let replyCode = reply.runs.first { $0.inlinePresentationIntent?.contains(.code) == true }
        XCTAssertEqual(replyCode?.swiftUI.foregroundColor, AgentChatMarkdown.codeForeground)
        XCTAssertEqual(replyCode?.swiftUI.backgroundColor, AgentChatMarkdown.codeBackground)

        let sent = AgentChatMarkdown.codeSpans("make *this* use `AgentChatView` and `a_b`, not ` ` or `open")
        XCTAssertEqual(String(sent.characters), "make *this* use AgentChatView and a_b, not   or `open")
        let styled = sent.runs.filter { $0.swiftUI.foregroundColor == AgentChatMarkdown.codeForeground }
            .map { String(sent[$0.range].characters) }
        XCTAssertEqual(styled, ["AgentChatView", "a_b", " "])
        XCTAssertNotNil(sent.runs.first { String(sent[$0.range].characters) == "AgentChatView" }?.swiftUI.font)
        XCTAssertEqual(String(AgentChatMarkdown.codeSpans("no code\nhere").characters), "no code\nhere")
    }

    func testInlineKeepsLineBreaksAndUnfinishedMarkdown() {
        XCTAssertEqual(String(AgentChatMarkdown.inline("one\ntwo").characters), "one\ntwo")
        XCTAssertEqual(String(AgentChatMarkdown.inline("2 * 3 * 4 and a_b_c").characters), "2 * 3 * 4 and a_b_c")
        XCTAssertEqual(String(AgentChatMarkdown.inline("an **unfinished bold").characters), "an **unfinished bold")
    }

    func testBareAddressesBecomeLinks() {
        let links = AgentChatMarkdown.detectedLinks(
            in: "See https://example.com/a/b?x=1, or mail team@example.com.", context: .init(fileExists: { _ in false }))
        XCTAssertEqual(links.map(\.url.absoluteString), ["https://example.com/a/b?x=1", "mailto:team@example.com"])

        let text = AgentChatMarkdown.inline("Open https://example.com/x now", context: .init(fileExists: { _ in false }))
        XCTAssertEqual(runs(text).first { $0.link != nil }?.text, "https://example.com/x")
    }

    func testPathsThatExistBecomeFileLinks() {
        let existing: Set<String> = [
            "/Users/me/dev/app/Sources/App/Main.swift", "/Users/me/dev/app/docs", "/tmp/out.log",
            NSHomeDirectory() + "/Library/Logs",
        ]
        let context = AgentChatMarkdown.LinkContext(baseDirectory: "/Users/me/dev/app", fileExists: existing.contains)
        let sentence = "Changed Sources/App/Main.swift:42 and docs/, logged to /tmp/out.log and ~/Library/Logs; "
            + "not and/or, 1/2 or /nowhere/at/all."
        let links = AgentChatMarkdown.detectedLinks(in: sentence, context: context)
        XCTAssertEqual(links.map { String(sentence[$0.range]) },
                       ["Sources/App/Main.swift:42", "docs/", "/tmp/out.log", "~/Library/Logs"])
        XCTAssertEqual(links.map(\.url.path), [
            "/Users/me/dev/app/Sources/App/Main.swift", "/Users/me/dev/app/docs", "/tmp/out.log",
            NSHomeDirectory() + "/Library/Logs",
        ])
        XCTAssertTrue(links.allSatisfy(\.url.isFileURL))

        // The full stop ending a sentence is left out of the link.
        let ended = AgentChatMarkdown.detectedLinks(in: "It is in /tmp/out.log.", context: context)
        XCTAssertEqual(ended.map { String("It is in /tmp/out.log."[$0.range]) }, ["/tmp/out.log"])

        // A path inside inline code is linked on the rendered text.
        let text = AgentChatMarkdown.inline("Edit `Sources/App/Main.swift` first.", context: context)
        let linked = runs(text).first { $0.link != nil }
        XCTAssertEqual(linked?.text, "Sources/App/Main.swift")
        XCTAssertEqual(linked?.link?.path, "/Users/me/dev/app/Sources/App/Main.swift")

        // Without a working folder a relative path is not guessed at.
        let unanchored = AgentChatMarkdown.LinkContext(baseDirectory: nil, fileExists: { _ in true })
        XCTAssertEqual(AgentChatMarkdown.detectedLinks(in: "see docs/readme.md", context: unanchored), [])
        // A web address's own path is never a file.
        XCTAssertEqual(
            AgentChatMarkdown.detectedLinks(in: "https://example.com/tmp/out.log", context: unanchored).map(\.url.scheme),
            ["https"])
    }
}
