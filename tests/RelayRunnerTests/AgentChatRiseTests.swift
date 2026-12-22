import XCTest
@testable import relay_runner

/// The feed's motion when a row arrives or leaves at its end.
final class AgentChatRiseTests: XCTestCase {
    func testAChangeAtTheFeedsEndGlidesTheRowsAboveByItsHeight() {
        var rise = AgentChatRise()
        rise.resized(to: 500, feed: "sky", following: true)
        XCTAssertEqual(rise.total, 0, "a first layout lands in place")
        rise.resized(to: 620, feed: "sky", following: true)
        XCTAssertEqual(rise.total, 120)
        rise.resized(to: 580, feed: "sky", following: true)
        XCTAssertEqual(rise.total, 80)
    }

    func testALongReplyGlidesOnlyTheLastOfItsHeight() {
        var rise = AgentChatRise()
        rise.resized(to: 500, feed: "sky", following: true)
        rise.resized(to: 1500, feed: "sky", following: true)
        XCTAssertEqual(rise.total, AgentChatLayout.riseLimit)
    }

    func testAnotherFeedOrOneScrolledUpInLandsInPlace() {
        var rise = AgentChatRise()
        rise.resized(to: 500, feed: "sky", following: true)
        rise.resized(to: 550, feed: "puck", following: true)
        XCTAssertEqual(rise.total, 0)
        rise.resized(to: 600, feed: "puck", following: false)
        XCTAssertEqual(rise.total, 0)
        rise.resized(to: 630, feed: "puck", following: true)
        XCTAssertEqual(rise.total, 30, "measured from the last height, not the last glide")
    }

    func testANewMessageTakesNoneOffTheTop() {
        var all = (0..<30).map { AgentChatMessage(role: .agent, text: "\($0)", date: Date()) }
        let first = AgentChatPanel.shown(all, from: nil).first
        XCTAssertEqual(first?.text, "10")
        all.append(AgentChatMessage(role: .agent, text: "30", date: Date()))
        XCTAssertEqual(AgentChatPanel.shown(all, from: first?.id).map(\.text), (10...30).map(String.init))
        XCTAssertEqual(AgentChatPanel.shown(all, from: UUID()).count, AgentChatLayout.feedPage)
    }
}
