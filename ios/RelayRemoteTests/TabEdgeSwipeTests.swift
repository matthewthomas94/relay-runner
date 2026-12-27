import SwiftUI
import XCTest
@testable import RelayRemote

/// RR-602: swiping in from a screen edge moves one tab along.
final class TabEdgeSwipeTests: XCTestCase {
    private let width = 400.0

    func testTheRightEdgeMovesOneTabRight() {
        XCTAssertEqual(TabEdgeSwipe.target(from: .agents, edge: .trailing), .workspace)
        XCTAssertEqual(TabEdgeSwipe.target(from: .workspace, edge: .trailing), .notetaker)
        XCTAssertEqual(TabEdgeSwipe.target(from: .notetaker, edge: .trailing), .settings)
        XCTAssertNil(TabEdgeSwipe.target(from: .settings, edge: .trailing))
    }

    func testTheLeftEdgeMovesOneTabLeft() {
        XCTAssertEqual(TabEdgeSwipe.target(from: .settings, edge: .leading), .notetaker)
        XCTAssertEqual(TabEdgeSwipe.target(from: .notetaker, edge: .leading), .workspace)
        XCTAssertEqual(TabEdgeSwipe.target(from: .workspace, edge: .leading), .agents)
        XCTAssertNil(TabEdgeSwipe.target(from: .agents, edge: .leading))
    }

    func testTheShiftFollowsTheFingerTowardsTheNextTab() {
        // From the right edge the finger moves left and the pages move right.
        XCTAssertEqual(TabEdgeSwipe.shift(translation: -100, width: width, edge: .trailing), 0.25)
        // From the left edge the finger moves right and the pages move left.
        XCTAssertEqual(TabEdgeSwipe.shift(translation: 300, width: width, edge: .leading), -0.75)
    }

    func testTheShiftStopsAtTheNextTabAndAtRest() {
        XCTAssertEqual(TabEdgeSwipe.shift(translation: -900, width: width, edge: .trailing), 1)
        // Back past the edge it started from, it rests rather than going the other way.
        XCTAssertEqual(TabEdgeSwipe.shift(translation: 40, width: width, edge: .trailing), 0)
        XCTAssertEqual(TabEdgeSwipe.shift(translation: -40, width: width, edge: .leading), 0)
        XCTAssertEqual(TabEdgeSwipe.progress(translation: -40, width: 0, edge: .trailing), 0)
    }

    func testLettingGoPastHalfwayCommits() {
        XCTAssertTrue(TabEdgeSwipe.commits(translation: -220, velocity: 0, width: width, edge: .trailing))
        XCTAssertTrue(TabEdgeSwipe.commits(translation: 220, velocity: 0, width: width, edge: .leading))
    }

    func testLettingGoShortOfHalfwayCancels() {
        XCTAssertFalse(TabEdgeSwipe.commits(translation: -150, velocity: 0, width: width, edge: .trailing))
        XCTAssertFalse(TabEdgeSwipe.commits(translation: 150, velocity: 0, width: width, edge: .leading))
    }

    func testAFlingCommitsEarly() {
        XCTAssertTrue(TabEdgeSwipe.commits(translation: -60, velocity: -900, width: width, edge: .trailing))
        XCTAssertTrue(TabEdgeSwipe.commits(translation: 60, velocity: 900, width: width, edge: .leading))
    }

    func testAFlickBackCancelsPastHalfway() {
        XCTAssertFalse(TabEdgeSwipe.commits(translation: -260, velocity: 800, width: width, edge: .trailing))
        XCTAssertFalse(TabEdgeSwipe.commits(translation: 260, velocity: -800, width: width, edge: .leading))
    }

    func testEdgeSwipesLaunchOption() {
        XCTAssertEqual(LaunchOptions(arguments: ["--edge-swipes=2"]).edgeSwipesEvery, 2)
        XCTAssertNil(LaunchOptions(arguments: []).edgeSwipesEvery)
    }
}
