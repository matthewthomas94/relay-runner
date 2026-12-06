import CryptoKit
import Foundation
import RelayRemoteKit
import RelayRemoteProtocol
import UIKit
import XCTest
@testable import RelayRemote

/// RR-617: snippets in an agent's chat: filed once, in order, kept across
/// launches, collapsed past twelve lines, and copied byte for byte.
@MainActor
final class SnippetTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("snippets-\(UUID().uuidString)")
        suite = "com.relayrunner.remote.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    /// A 2,000-character multi-line command with quotes, a tab, a CRLF and non-ASCII text.
    static let command: String = {
        var lines = ["#!/bin/zsh", "set -euo pipefail\r", "echo \"Removing… ✓\"\t# done"]
        for index in 0..<40 { lines.append("rm -rf \"$HOME/Library/Application Support/Example \(index)\" || true") }
        return String(lines.joined(separator: "\n").prefix(2000))
    }()

    private func header(id: String = UUID().uuidString.lowercased(), agent: String? = "george") -> Media {
        Media(seq: 1, mediaId: id, agent: agent, kind: .snippet, mime: "text/plain; charset=utf-8",
              filename: "snippet.txt", byteSize: Self.command.utf8.count, sha256: String(repeating: "a", count: 64),
              caption: "Uninstall command", language: "bash")
    }

    func testASnippetIsFiledOnceInOrderAndKeptAcrossLaunches() {
        let agents = AgentsModel(store: ChatStore(directory: directory), defaults: defaults)
        agents.select("puck")
        agents.receive(.speech(Speech(seq: 10, kind: .final, source: .orchestrator, text: "I’ve sent you the command to copy.",
                                      agent: "george")))
        let snippet = header()
        agents.receive(.media(snippet))
        // The Mac offers an item again on every connection until the phone has it.
        agents.receive(.media(snippet))
        agents.receive(.speech(Speech(seq: 11, kind: .final, source: .orchestrator, text: "Anything else?", agent: "george")))

        let chat = agents.chat("george")
        XCTAssertEqual(chat.map(\.role), [.agent, .media, .agent])
        XCTAssertEqual(chat[1].text, "Uninstall command")
        XCTAssertEqual(chat[1].media?.kind, .snippet)
        XCTAssertEqual(chat[1].media?.language, "bash")
        XCTAssertEqual(chat[1].media?.id, snippet.mediaId)
        XCTAssertTrue(agents.marked.contains("george"), "a snippet for another agent marks its tab")

        let relaunched = AgentsModel(store: ChatStore(directory: directory), defaults: defaults)
        XCTAssertEqual(relaunched.chat("george"), chat)
    }

    func testAChatSavedBeforeSnippetsStillLoads() throws {
        // A chat written by a build without `language`.
        let old = #"[{"id":"6F1D2C3B-4A5E-4F60-8A7B-9C0D1E2F3A4B","role":"media","text":"","date":786000000,"media":{"id":"m1","kind":"image","filename":"a.png","width":4,"height":3}}]"#
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: directory.appendingPathComponent("sky.json"))
        let chat = ChatStore(directory: directory).load("sky")
        XCTAssertEqual(chat.count, 1)
        XCTAssertNil(chat.first?.media?.language)
        XCTAssertEqual(chat.first?.media?.kind, .image)
    }

    func testTheBubbleCollapsesPastTwelveLines() {
        XCTAssertEqual(SnippetBubble.collapsedLines, 12)
        let lines = Self.command.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
        let collapsed = SnippetText.collapsed(Self.command, lines: SnippetBubble.collapsedLines)
        XCTAssertEqual(collapsed.shown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count, 12)
        XCTAssertEqual(collapsed.hidden, lines - 12)
        XCTAssertEqual(SnippetBubble.toggleTitle(expanded: false, hidden: collapsed.hidden),
                       "Show all · \(lines - 12) more lines")
        XCTAssertEqual(SnippetBubble.toggleTitle(expanded: false, hidden: 1), "Show all · 1 more line")
        XCTAssertEqual(SnippetBubble.toggleTitle(expanded: true, hidden: 9), "Show less")
        XCTAssertEqual(SnippetText.collapsed("ls -la", lines: 12).hidden, 0, "a short snippet has no Show all")
    }

    func testCopyPutsTheExactBytesOnTheClipboard() throws {
        let pasteboard = try XCTUnwrap(UIPasteboard(name: UIPasteboard.Name("rr617-\(UUID().uuidString)"), create: true))
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        SnippetBubble.copy(Self.command, to: pasteboard)
        XCTAssertEqual(pasteboard.string, Self.command)
        XCTAssertEqual(pasteboard.string.map { Data($0.utf8) }, Data(Self.command.utf8))
    }

    func testAReceivedSnippetIsReadFromItsFile() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let inbox = MediaInbox(directory: directory.appendingPathComponent("media"))
        let data = Data(Self.command.utf8)
        let snippet = Media(seq: 1, mediaId: UUID().uuidString.lowercased(), agent: "george", kind: .snippet,
                            mime: "text/plain; charset=utf-8", filename: "snippet.txt", byteSize: data.count,
                            sha256: SHA256Hex.of(data), caption: "Uninstall command", language: "bash")
        _ = inbox.receive(snippet)
        _ = inbox.receive(MediaChunk(mediaId: snippet.mediaId, part: 0, parts: 1, data: data.base64EncodedString(), last: true))
        XCTAssertEqual(SnippetFiles.text(of: inbox.items[snippet.mediaId]), Self.command)
        XCTAssertNil(SnippetFiles.text(of: nil))
    }

    func testLinkRowsShowTheAddressWithoutItsScheme() {
        XCTAssertEqual(LinkCard.shortAddress(URL(string: "https://www.github.com/example/app/pull/61/")!),
                       "github.com/example/app/pull/61")
        XCTAssertEqual(LinkCard.shortAddress(URL(string: "http://localhost:3000/trails")!), "localhost:3000/trails")
        XCTAssertEqual(LinkCardList.links(in: "See https://github.com/example/app/pull/61 and README.md").count, 1)
        let ready = LinkPreviewState.ready(CachedLinkPreview(url: "https://github.com/x", title: "Fix the dividers",
                                                             siteName: "GitHub"))
        XCTAssertEqual(LinkCard.accessibilityLabel(url: URL(string: "https://github.com/x")!, state: ready),
                       "Fix the dividers, GitHub")
        XCTAssertEqual(LinkCard.accessibilityLabel(url: URL(string: "http://localhost:3000/")!, state: .plain),
                       "Link, localhost:3000")
    }
}

private enum SHA256Hex {
    static func of(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
