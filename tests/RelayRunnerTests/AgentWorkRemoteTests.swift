import Foundation
import RelayRemoteProtocol
import XCTest
@testable import relay_runner

/// The Mac chat's work, as the phone gets it in `agent_work` (user,
/// 2026-12-20: the phone's agent view carries the Mac's newer chat).
@MainActor
final class AgentWorkRemoteTests: XCTestCase {
    private var directory: URL!

    private final class FakeLink: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        func send(_ frame: Frame) -> Bool { true }
        func connectIfNeeded() {}
        func close() {}
    }

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func chat(with messages: [AgentChatMessage]) -> AgentChatModel {
        let store = AgentChatStore(directory: directory)
        store.save(messages, for: .sky)
        return AgentChatModel(store: store, link: FakeLink())
    }

    func testTheNewestToolRowAndCompactionGoToThePhone() throws {
        var old = AgentChatMessage(role: .status, text: "", date: Date(timeIntervalSince1970: 1))
        old.tools = [AgentChatToolStep(id: "a", tool: "Read", verb: "Read", target: "/repo/old.swift", state: .done)]
        var row = AgentChatMessage(role: .status, text: "", date: Date(timeIntervalSince1970: 2))
        row.tools = [AgentChatToolStep(id: "b", tool: "Edit", verb: "Edited", target: "/repo/Sources/App.swift",
                                       state: .done, diff: [AgentChatDiffLine(kind: .added, text: "x")], added: 1,
                                       removed: 0)]
        let compaction = AgentChatMessage(role: .status, text: AgentChatEvent.compacted,
                                          date: Date(timeIntervalSince1970: 3), status: .compaction)
        let model = chat(with: [old, row, compaction])

        let work = AgentWorkRemotePublisher.work(for: .sky, in: model, workingDirectory: "/repo", now: Date())
        XCTAssertEqual(work.agent, "sky")
        XCTAssertEqual(work.rowId, row.id.uuidString.lowercased())
        XCTAssertEqual(work.steps, [WorkStep(id: "b", verb: "Edited", target: "Sources/App.swift", state: .done,
                                             diff: [ChatDiffLine(kind: .added, text: "x")], added: 1, removed: 0)])
        XCTAssertFalse(work.working)
        XCTAssertEqual(work.compaction, AgentChatEvent.compacted)
        XCTAssertEqual(work.compactionId, compaction.id.uuidString.lowercased())

        // Sent once when it changes, and kept for a phone that connects later.
        let publisher = AgentWorkRemotePublisher()
        publisher.chat = model
        var sent: [Frame] = []
        publisher.broadcast = { sent.append($0) }
        publisher.refresh()
        publisher.refresh()
        XCTAssertEqual(sent.count, SessionAgent.allCases.count, "one frame per agent, then none until a change")
        XCTAssertEqual(publisher.currentLines.count, SessionAgent.allCases.count)
        XCTAssertTrue(sent.contains(.agentWork(AgentWorkRemotePublisher.work(for: .sky, in: model,
                                                                             workingDirectory: nil, now: Date()))))
    }

    /// A command the phone sent gets its printed output as parts with the snippet.
    func testACommandsReportRidesWithItsSnippet() throws {
        var snippet = try RelayRemoteSnippet(text: "Context usage", title: "/context", language: nil)
        snippet.report = CommandReport(parts: [.markdown("Hello")])
        let staged = directory.appendingPathComponent("s")
        XCTAssertEqual(try snippet.prepare(to: staged).report, snippet.report)
        snippet.report = CommandReport(parts: [.picture(String(repeating: "x", count: 40_000))])
        XCTAssertNil(try snippet.prepare(to: staged).report, "too big for the media frame: the phone shows the text")
    }
}
