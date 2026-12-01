import RelayRemoteProtocol
import XCTest
@testable import RelayRemoteKit

/// RR-543: grouping, filtering and the pushed-update path of the Workspace
/// tab's list, against the scripted Mac.
@MainActor
final class WorkspaceListingTests: XCTestCase {
    private let state = WorkspaceState(
        projects: [WorkspaceProject(id: "p1", name: "relay-runner"), WorkspaceProject(id: "p2", name: "cad-engine"),
                   WorkspaceProject(id: "p3", name: "empty")],
        tickets: [
            WorkspaceTicket(id: "RR-3", title: "Backlog one", status: .backlog, projectId: "p1"),
            WorkspaceTicket(id: "RR-1", title: "Running", status: .inProgress, projectId: "p1", agent: "george"),
            WorkspaceTicket(id: "CE-8", title: "Review", status: .inProgress, projectId: "p2", agent: "sky"),
            WorkspaceTicket(id: "RR-2", title: "Waiting", status: .queued, projectId: "p1"),
        ])

    func testGroupsAreOrderedAndEmptyOnesHidden() {
        let all = WorkspaceListing(state)
        XCTAssertEqual(all.groups.map(\.status), [.inProgress, .queued, .backlog])
        XCTAssertEqual(all.groups[0].tickets.map(\.id), ["RR-1", "CE-8"], "the Mac's order within a group")
        let cad = WorkspaceListing(state, project: "p2")
        XCTAssertEqual(cad.groups.map(\.status), [.inProgress])
        XCTAssertEqual(WorkspaceListing(state, project: "p3").groups, [])
        XCTAssertTrue(WorkspaceListing(state, project: "p3").isEmpty)
        XCTAssertTrue(WorkspaceListing(WorkspaceState(projects: [], tickets: [])).isEmpty)
    }

    func testTabsAreAllThenEachProjectWithCounts() {
        let tabs = WorkspaceListing(state).tabs
        XCTAssertEqual(tabs.map(\.name), ["All", "relay-runner", "cad-engine", "empty"])
        XCTAssertEqual(tabs.map(\.count), [4, 3, 1, 0])
        XCTAssertEqual(tabs.map(\.id), [nil, "p1", "p2", "p3"])
        XCTAssertEqual(WorkspaceListing(state, project: "p1").tabs, tabs, "filtering keeps the strip")
    }

    func testFilteringAndUnknownSelection() {
        let relay = WorkspaceListing(state, project: "p1")
        XCTAssertEqual(relay.groups.flatMap(\.tickets).map(\.id), ["RR-1", "RR-2", "RR-3"])
        XCTAssertEqual(WorkspaceListing(state, project: "gone").groups, WorkspaceListing(state).groups)
        XCTAssertEqual(relay.projectName(of: state.tickets[2]), "cad-engine")
    }

    func testTruncatedFlag() {
        XCTAssertFalse(WorkspaceListing(state).truncated)
        var cut = state
        cut.truncated = true
        XCTAssertTrue(WorkspaceListing(cut).truncated)
    }

    func testPushedStateAndRefreshReachTheSession() async throws {
        let mac = FakeMac()
        mac.sessionRunning = false
        mac.workspace = state
        let transport = FakeTransport(mac: mac)
        let session = Fixtures.session(transport: transport, clock: TestClock())
        session.start()
        await eventually { session.state == .connectedToApp }
        XCTAssertTrue(session.requestWorkspace())
        await eventually { session.workspace == state }
        XCTAssertEqual(WorkspaceListing(try XCTUnwrap(session.workspace)).groups.count, 3)

        let changed = WorkspaceState(projects: state.projects, tickets: [state.tickets[1]], truncated: true)
        mac.workspace = changed
        XCTAssertTrue(session.requestWorkspace(), "pull to refresh asks again")
        await eventually { session.workspace == changed }
        XCTAssertEqual(mac.workspaceCommands.count, 2)
        XCTAssertTrue(WorkspaceListing(try XCTUnwrap(session.workspace)).truncated)
        session.stop()
    }

    func testAnErrorFromTheMacIsKept() async throws {
        let mac = FakeMac()
        mac.sessionRunning = false
        mac.workspace = WorkspaceState(projects: [], tickets: [], error: "The Workspace is not available.")
        let session = Fixtures.session(transport: FakeTransport(mac: mac), clock: TestClock())
        session.start()
        await eventually { session.state == .connectedToApp }
        session.requestWorkspace()
        await eventually { session.workspace?.error != nil }
        XCTAssertEqual(session.workspace?.error, "The Workspace is not available.")
        session.stop()
    }

    func testStaleFlag() {
        XCTAssertFalse(WorkspaceListing(state).stale)
        var kept = state
        kept.stale = true
        XCTAssertTrue(WorkspaceListing(kept).stale)
        XCTAssertEqual(WorkspaceListing(kept).groups, WorkspaceListing(state).groups, "the tickets still show")
    }

    /// RR-585: an error after a good list keeps the list, marked stale; the
    /// error stands only when there has never been a list.
    func testAnErrorAfterAGoodListKeepsTheListMarkedStale() {
        let error = WorkspaceState(projects: [], tickets: [], error: "The Mac's workspace service did not answer in time.")
        XCTAssertEqual(SessionCore.workspace(error, keeping: nil), error, "a first load shows the error")
        let kept = SessionCore.workspace(error, keeping: state)
        XCTAssertEqual(kept.tickets, state.tickets)
        XCTAssertEqual(kept.projects, state.projects)
        XCTAssertNil(kept.error)
        XCTAssertEqual(kept.stale, true)
        XCTAssertEqual(SessionCore.workspace(error, keeping: error), error, "an error never becomes a list")
        XCTAssertEqual(SessionCore.workspace(state, keeping: kept), state, "a good list replaces a stale one")
        var macStale = state
        macStale.stale = true
        XCTAssertEqual(SessionCore.workspace(macStale, keeping: nil), macStale, "the Mac's own stale list is shown as sent")
    }

    func testAnErrorAfterAGoodListReachesTheSessionAsTheStaleList() async throws {
        let mac = FakeMac()
        mac.sessionRunning = false
        mac.workspace = state
        let session = Fixtures.session(transport: FakeTransport(mac: mac), clock: TestClock())
        session.start()
        await eventually { session.state == .connectedToApp }
        session.requestWorkspace()
        await eventually { session.workspace == state }
        mac.workspace = WorkspaceState(projects: [], tickets: [], error: "The Mac's workspace service did not answer in time.")
        session.requestWorkspace()
        await eventually { session.workspace?.stale == true }
        XCTAssertEqual(session.workspace?.tickets, state.tickets)
        XCTAssertNil(session.workspace?.error)
        mac.workspace = state
        session.requestWorkspace()
        await eventually { session.workspace == state }
        session.stop()
    }

    func testTruncatedRoundTripsAndAbsentMeansComplete() throws {
        let data = try JSONEncoder().encode(WorkspaceState(projects: [], tickets: [], truncated: true))
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceState.self, from: data).truncated, true)
        let bare = Data(#"{"projects":[],"tickets":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(WorkspaceState.self, from: bare).truncated)
    }
}
