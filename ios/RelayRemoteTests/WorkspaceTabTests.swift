import Foundation
import Network
import RelayRemoteKit
import RelayRemoteProtocol
import XCTest
@testable import RelayRemote

/// RR-603: a Mac reached over the kit's `RemoteTransport` that the test
/// scripts: connects can fail or wait, and `answer` replies to what the phone sends.
private final class LinkConnection: RemoteConnection, @unchecked Sendable {
    let lines: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let lock = NSLock()
    private var sent: [Data] = []
    var answer: ((Frame, LinkConnection) -> Void)?

    init() {
        (lines, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    }

    func send(_ line: Data) {
        lock.withLock { sent.append(line) }
        if let frame = try? FrameCodec.decode(line) { answer?(frame, self) }
    }

    func close() { continuation.finish() }

    func deliver(_ frame: Frame) {
        continuation.yield(try! FrameCodec.encode(frame).dropLast())
    }

    var sentFrames: [Frame] { lock.withLock { sent }.compactMap { try? FrameCodec.decode($0) } }
}

private final class Link: @unchecked Sendable {
    private let lock = NSLock()
    private var failuresLeft: Int
    private var open: Bool
    private var backoffHeld: Bool
    private var graceOver = false
    private var retryHeld = false
    private(set) var connections: [LinkConnection] = []
    /// Answers each new connection's frames; the default welcomes and lists `workspace`.
    var workspace = WorkspaceState(projects: [WorkspaceProject(id: "p", name: "relay-runner")],
                                   tickets: [WorkspaceTicket(id: "RR-1", title: "One", status: .queued, projectId: "p")])
    var refusals = 0

    init(failures: Int = 0, open: Bool = true, holdBackoff: Bool = false) {
        failuresLeft = failures
        self.open = open
        backoffHeld = holdBackoff
    }

    func openConnects() { lock.withLock { open = true } }
    func releaseBackoff() { lock.withLock { backoffHeld = false } }
    func endGrace() { lock.withLock { graceOver = true } }
    func holdRetries(_ held: Bool) { lock.withLock { retryHeld = held } }
    private var attemptCount = 0
    var attempts: Int { lock.withLock { attemptCount } }
    var last: LinkConnection? { lock.withLock { connections.last } }

    private func wait(until condition: @escaping () -> Bool) async throws {
        while !lock.withLock(condition) { try await Task.sleep(nanoseconds: 2_000_000) }
    }

    var environment: SessionEnvironment {
        SessionEnvironment(
            now: { ProcessInfo.processInfo.systemUptime },
            sleep: { [self] reason, _ in
                switch reason {
                case .backoff: try await wait { !self.backoffHeld }
                case .grace: try await wait { self.graceOver }
                case .workspaceRetry: try await wait { !self.retryHeld }
                case .handshake, .ping, .linkPreview, .notes, .notesRetry, .recording: try await Task.sleep(nanoseconds: 3_600_000_000_000)
                }
            },
            random: { $0.upperBound }, wallClock: { 0 })
    }

    var transport: RemoteTransport { Transport(link: self) }

    private struct Transport: RemoteTransport {
        let link: Link

        func connect(to endpoint: NWEndpoint, credentials: SSHCredentials) async throws -> RemoteConnection {
            try await link.connect()
        }
    }

    private func connect() async throws -> RemoteConnection {
        let fails = lock.withLock { () -> Bool in
            attemptCount += 1
            guard failuresLeft > 0 else { return false }
            failuresLeft -= 1
            return true
        }
        if fails { throw RemoteFailure.unreachable }
        try await wait { self.open }
        let connection = LinkConnection()
        connection.answer = { [weak self] frame, connection in
            guard let self else { return }
            switch frame {
            case .hello:
                connection.deliver(.welcome(Welcome(sessionState: "running", serverSeq: 0, resumedFrom: nil,
                                                    dropped: false)))
            case .workspaceCommand:
                let refused = lock.withLock { () -> Bool in
                    guard self.refusals > 0 else { return false }
                    self.refusals -= 1
                    return true
                }
                connection.deliver(refused ? .error(ErrorFrame(code: "app_unavailable", message: "not running"))
                                           : .workspaceState(lock.withLock { self.workspace }))
            default:
                break
            }
        }
        lock.withLock { connections.append(connection) }
        return connection
    }

    @MainActor
    func session() -> RemoteSession {
        let configuration = SessionConfiguration(
            deviceID: "phone-1", deviceName: "iPhone", appVersion: "0.1",
            credentials: SSHCredentials(user: "me",
                                        privateKey: try! DeviceKeyStore.loadOrCreate(
                                            in: InMemorySecretStore(), secureEnclaveAvailable: false).privateKey,
                                        pinnedHostKeys: ["SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU"]))
        return RemoteSession(configuration: configuration, transport: transport,
                             endpoints: StaticEndpoints([.hostPort(host: "192.0.2.1", port: 22)]),
                             environment: environment, log: .silent)
    }
}

/// RR-543: which body the Workspace tab shows for each feed.
final class WorkspaceTabTests: XCTestCase {
    private let ticket = WorkspaceTicket(id: "RR-1", title: "One", status: .queued, projectId: "p")
    private let projects = [WorkspaceProject(id: "p", name: "relay-runner")]

    func testNothingYetIsLoading() {
        XCTAssertEqual(WorkspacePhase(WorkspaceFeed(sample: nil), project: nil), .loading)
    }

    func testAListShowsItsGroups() {
        let state = WorkspaceState(projects: projects, tickets: [ticket])
        guard case .list(let listing) = WorkspacePhase(WorkspaceFeed(sample: state), project: nil) else {
            return XCTFail("expected a list")
        }
        XCTAssertEqual(listing.groups.map(\.status), [.queued])
    }

    func testAnEmptyListIsStillAListSoTheEmptyLineShows() {
        guard case .list(let listing) = WorkspacePhase(
            WorkspaceFeed(sample: WorkspaceState(projects: projects, tickets: [])), project: nil)
        else { return XCTFail("expected a list") }
        XCTAssertTrue(listing.isEmpty)
    }

    func testTheMacsErrorShowsAsAnError() {
        let state = WorkspaceState(projects: [], tickets: [], error: "unsupported")
        XCTAssertEqual(WorkspacePhase(WorkspaceFeed(sample: state), project: nil), .error("unsupported"))
    }

    func testUnreachableKeepsTheLastListAndWithoutOneStaysQuiet() {
        let state = WorkspaceState(projects: projects, tickets: [ticket])
        let kept = WorkspacePhase(WorkspaceFeed(sample: state, isUnreachable: true), project: nil)
        guard case .list = kept else { return XCTFail("the last list stays under the banner") }
        XCTAssertEqual(WorkspacePhase(WorkspaceFeed(sample: nil, isUnreachable: true), project: nil), .loading)
    }

    /// RR-585/606: a list the Mac could not refresh still shows its tickets,
    /// under the Retrying banner.
    func testAStaleListKeepsItsTicketsUnderTheRetryingBanner() {
        let state = WorkspaceState(projects: projects, tickets: [ticket], stale: true)
        guard case .list(let listing) = WorkspacePhase(WorkspaceFeed(sample: state), project: nil) else {
            return XCTFail("a stale list is still a list")
        }
        XCTAssertTrue(listing.stale)
        XCTAssertEqual(listing.groups.flatMap(\.tickets).map(\.id), ["RR-1"])
        XCTAssertTrue(WorkspaceFeed(sample: state).isStale)
        XCTAssertTrue(WorkspaceTabView.retryingBanner.isBusy)
        XCTAssertEqual(WorkspaceTabView.retryingBanner.title, "Retrying now")
        XCTAssertNil(WorkspaceTabView.retryingBanner.action)
    }

    /// RR-606: a fresh answer hides the banner; unreachable leaves only its own.
    func testFreshHidesTheBannerAndUnreachableWins() {
        XCTAssertFalse(WorkspaceFeed(sample: WorkspaceState(projects: projects, tickets: [ticket])).isStale)
        let stale = WorkspaceState(projects: projects, tickets: [ticket], stale: true)
        XCTAssertFalse(WorkspaceFeed(sample: stale, isUnreachable: true).isStale)
    }

    /// RR-606: requests repeat on 2, 4, 8 s then every 15 s, and stop when cancelled.
    @MainActor
    func testRetryRepeatsOnTheBackoffAndStopsWhenCancelled() async {
        var delays: [Duration] = []
        var asks = 0
        let task = Task { @MainActor in
            await WorkspaceRetry.run(refresh: { asks += 1 }, sleep: { delay in
                delays.append(delay)
                if delays.count == 6 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        await task.value
        XCTAssertEqual(delays, [.seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(15), .seconds(15)])
        XCTAssertEqual(asks, 5, "cancelled during the last sleep, so that one never asks")
    }

    /// RR-606: a cancelled sleep (fresh list, backgrounded) asks nothing more.
    @MainActor
    func testRetryStopsWhenTheSleepIsCancelled() async {
        var asks = 0
        await WorkspaceRetry.run(refresh: { asks += 1 }, sleep: { _ in throw CancellationError() })
        XCTAssertEqual(asks, 0)
    }

    /// RR-585: the full-screen error shows only when no list ever loaded; an
    /// error after a good list keeps that list, marked stale.
    func testTheFullScreenErrorShowsOnlyOnAFirstLoad() {
        let good = WorkspaceState(projects: projects, tickets: [ticket])
        let failed = WorkspaceState(projects: projects, tickets: [], error: "The Mac's workspace service did not answer in time.")
        XCTAssertEqual(WorkspacePhase(WorkspaceFeed(sample: SessionCore.workspace(failed, keeping: nil)), project: nil),
                       .error("The Mac's workspace service did not answer in time."))
        guard case .list(let listing) = WorkspacePhase(
            WorkspaceFeed(sample: SessionCore.workspace(failed, keeping: good)), project: nil)
        else { return XCTFail("the last list stays") }
        XCTAssertTrue(listing.stale)
        XCTAssertEqual(listing.groups.flatMap(\.tickets).map(\.id), ["RR-1"])
    }

    func testTheSelectedProjectFilters() {
        let other = WorkspaceTicket(id: "X-1", title: "Other", status: .backlog, projectId: "q")
        let state = WorkspaceState(projects: projects + [WorkspaceProject(id: "q", name: "x")], tickets: [ticket, other])
        guard case .list(let listing) = WorkspacePhase(WorkspaceFeed(sample: state), project: "q") else {
            return XCTFail("expected a list")
        }
        XCTAssertEqual(listing.groups.flatMap(\.tickets).map(\.id), ["X-1"])
    }

    @MainActor
    func testTheProjectSelectionLastsForTheAppSession() {
        let model = AppModel()
        model.workspaceProject = "q"
        XCTAssertEqual(model.workspaceProject, "q")
    }

    // MARK: - First load (RR-603)

    @MainActor
    private func phase(_ session: RemoteSession) -> WorkspacePhase {
        WorkspacePhase(WorkspaceFeed(session: session), project: nil)
    }

    @MainActor
    private func eventually(timeout: Double = 3, file: StaticString = #filePath, line: UInt = #line,
                            _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("condition not met in \(timeout)s", file: file, line: line)
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    /// Opening the tab while the session connects late, after a first attempt
    /// that fails, shows the skeleton throughout, never the banner or an error,
    /// and the list arrives without the tab asking again once connected.
    @MainActor
    func testASessionThatConnectsLateGoesFromSkeletonToTheList() async {
        let link = Link(failures: 1, open: false, holdBackoff: true)
        let session = link.session()
        XCTAssertFalse(WorkspaceFeed(session: session).isUnreachable, "not tried yet")
        XCTAssertEqual(phase(session), .loading)
        // As the app does on activation and the tab's `onAppear` does, before any channel is up.
        XCTAssertFalse(session.requestWorkspace())
        session.start()

        await eventually { if case .waiting = session.state { true } else { false } }
        XCTAssertFalse(WorkspaceFeed(session: session).isUnreachable, "a failed first attempt is within the grace")
        XCTAssertEqual(phase(session), .loading)

        link.releaseBackoff()
        await eventually { session.state == .connecting && link.attempts == 2 }
        XCTAssertFalse(WorkspaceFeed(session: session).isUnreachable)
        XCTAssertEqual(phase(session), .loading)

        link.openConnects()
        await eventually { if case .list = self.phase(session) { true } else { false } }
        XCTAssertEqual(session.state, .connected)
        XCTAssertFalse(WorkspaceFeed(session: session).isUnreachable)
        XCTAssertEqual(link.last?.sentFrames.filter { if case .workspaceCommand = $0 { true } else { false } }.count, 1,
                       "the queued request went out once")

        // Back from the background: the kept list stays, undimmed, while it reconnects.
        session.stop()
        XCTAssertEqual(session.state, .idle)
        XCTAssertFalse(WorkspaceFeed(session: session).isUnreachable)
        guard case .list = phase(session) else { return XCTFail("the list is kept") }
        session.start()
        await eventually { link.last?.sentFrames.contains { if case .workspaceCommand = $0 { true } else { false } } == true
            && session.state == .connected }
        XCTAssertFalse(WorkspaceFeed(session: session).isUnreachable)
        session.stop()
    }

    /// A Mac that stays out of reach shows the banner once the grace has passed.
    @MainActor
    func testARealOutageShowsTheBannerAfterTheGrace() async {
        let link = Link(failures: .max)
        let session = link.session()
        session.requestWorkspace()
        session.start()
        await eventually { link.attempts >= 2 }
        XCTAssertFalse(WorkspaceFeed(session: session).isUnreachable)

        link.endGrace()
        await eventually { WorkspaceFeed(session: session).isUnreachable }
        XCTAssertEqual(phase(session), .loading, "an empty body under the banner, as before")
        session.stop()
    }

    /// A first request the helper answers with `app_unavailable` keeps the
    /// skeleton, is asked again, and the list arrives with no error shown.
    @MainActor
    func testAFirstRequestRefusedAsAppUnavailableThenAnsweredLoadsTheList() async {
        let link = Link()
        link.refusals = 1
        link.holdRetries(true)
        let session = link.session()
        session.requestWorkspace()
        session.start()
        await eventually { session.lastError?.code == "app_unavailable" }
        XCTAssertEqual(phase(session), .loading, "no error or Retry for a refusal that is asked again")
        XCTAssertFalse(WorkspaceFeed(session: session).isUnreachable)

        link.holdRetries(false)
        await eventually { if case .list = self.phase(session) { true } else { false } }
        XCTAssertFalse(session.workspaceUnavailable)
        session.stop()
    }

    func testSampleLaunchOption() {
        XCTAssertEqual(LaunchOptions(arguments: ["--workspace-sample=empty"]).workspaceSample, "empty")
    }
}
