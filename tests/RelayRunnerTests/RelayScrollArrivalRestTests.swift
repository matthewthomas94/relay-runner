import XCTest
@testable import relay_runner

final class RelayScrollArrivalRestTests: XCTestCase {
    func testDriftNearTheStartRestsWhileArriving() {
        XCTAssertTrue(RelayScrollArrivalRest.shouldRest(offset: 3, userHasScrolled: false, sinceArrival: 0.5))
    }

    func testAtTheStartNeedsNoRest() {
        XCTAssertFalse(RelayScrollArrivalRest.shouldRest(offset: 0, userHasScrolled: false, sinceArrival: 0.5))
    }

    func testUserScrollingIsLeftAlone() {
        XCTAssertFalse(RelayScrollArrivalRest.shouldRest(offset: 3, userHasScrolled: true, sinceArrival: 0.5))
    }

    func testFarOrLateOffsetsAreLeftAlone() {
        XCTAssertFalse(RelayScrollArrivalRest.shouldRest(offset: 40, userHasScrolled: false, sinceArrival: 0.5))
        XCTAssertFalse(RelayScrollArrivalRest.shouldRest(offset: 3, userHasScrolled: false, sinceArrival: 5))
    }
}
