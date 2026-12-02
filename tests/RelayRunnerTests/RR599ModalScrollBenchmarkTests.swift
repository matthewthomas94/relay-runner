import AppKit
import Darwin
import QuartzCore
import SwiftUI
import XCTest
@testable import relay_runner

/// Opt-in measurement harness for RR-599: frame times while a long ticket
/// scrolls inside the Workspace's ticket-detail modal, mounted in the real
/// `ProgramBoardOverlayView` over a full board. The normal suite skips it;
/// run with `RR599_BENCHMARK=modal`.
///
/// Each display frame posts one pixel scroll-wheel event to the modal's
/// scroll view, then flushes the frame the way the run loop would. It records
/// the main thread's work for that frame and the interval between frames.
@MainActor
final class RR599ModalScrollBenchmarkTests: XCTestCase {
    func testTicketDetailModalScrollFrameTimes() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RR599_BENCHMARK"] == "modal")

        let model = ProgramBoardViewModel()
        model.snapshot = dashboard(
            backlog: tickets(prefix: "RR-BACKLOG", status: .backlog, count: 24),
            ready: tickets(prefix: "RR-READY", status: .ready, count: 12),
            inProgress: tickets(prefix: "RR-PROGRESS", status: .inProgress, count: 8),
            done: tickets(prefix: "RR-DONE", status: .done, count: 40)
        )
        model.selectedTicketDetail = longTicketDetail()
        let workspace = WorkspaceViewModel()
        workspace.isGeneralContext = false
        workspace.configure(showsWorkTab: true, showsTerminalTab: false, showsSettingsTab: false, initialTab: .work)
        let host = NSHostingView(rootView: ProgramBoardOverlayView(
            model: model,
            workspace: workspace,
            settingsContent: nil,
            terminalContent: { _ in nil },
            onDismiss: {},
            onWorkspaceTabChange: { _ in },
            onRefresh: {},
            onStartSession: { _ in },
            onEndSession: {},
            onCreateStart: { _ in },
            onCreateCommit: { _ in },
            onCreateCancel: {},
            onEditStart: { _ in },
            onEditCommit: { _ in },
            onEditCancel: {},
            onDelete: { _ in },
            onSpikeFollowupStart: { _ in },
            onSpikeFollowupReview: { _, _, _, _ in },
            onSpikeFollowupClose: {},
            onDrop: { _, _, _ in }
        ))
        let panelFrame = CGRect(x: 0, y: 0, width: 1_512, height: 900)
        let panel = BoardOverlayPanel()
        panel.setFrame(panelFrame, display: false)
        host.frame = CGRect(origin: .zero, size: panelFrame.size)
        let revealContainer = BoardRevealContainerView(
            frame: CGRect(origin: .zero, size: panelFrame.size),
            contentView: host,
            displayGeometry: NotchStatusDisplayGeometry(screenFrame: panelFrame),
            startsLoading: false
        )
        panel.contentView = revealContainer
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        revealContainer.layoutSubtreeIfNeeded()
        let revealed = expectation(description: "Workspace revealed")
        revealContainer.animateReveal { revealed.fulfill() }
        wait(for: [revealed], timeout: 30)
        // Let the modal's entrance finish.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        let marker = try XCTUnwrap(firstView(ofType: ProgramTicketDetailTopBoundaryView.self, in: host))
        let container = try XCTUnwrap(marker.boardOverlayScrollContainerAncestor)
        let scrollView = try XCTUnwrap(firstView(ofType: NSScrollView.self, in: container))
        let maxOffset = (scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.height
        XCTAssertGreaterThan(maxOffset, 2_000, "The fixture ticket must be long enough to scroll")

        let driver = ScrollDriver(scrollView: scrollView, window: panel, maxOffset: maxOffset)
        let link = panel.contentView!.displayLink(target: driver, selector: #selector(ScrollDriver.tick(_:)))
        link.add(to: .main, forMode: .common)
        // Lets an outside profiler start sampling as the scrolling starts.
        if let path = ProcessInfo.processInfo.environment["RR599_BENCHMARK_MARK"] {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        // For a screen recording: hold the open modal still for this many
        // seconds before scrolling, and again after.
        let hold = TimeInterval(ProcessInfo.processInfo.environment["RR599_BENCHMARK_HOLD"] ?? "") ?? 0
        if hold > 0 {
            link.isPaused = true
            RunLoop.current.run(until: Date().addingTimeInterval(hold))
            link.isPaused = false
        }
        let deadline = Date().addingTimeInterval(120)
        while driver.work.count < ScrollDriver.frames, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        link.invalidate()
        if hold > 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(hold))
        }

        let report = driver.report()
        print("RR599 modal scroll: \(report)")
        if let path = ProcessInfo.processInfo.environment["RR599_BENCHMARK_OUT"] {
            try (report + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(driver.work.count, ScrollDriver.frames)
    }

    private func firstView<T: NSView>(ofType type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let match = firstView(ofType: type, in: subview) { return match }
        }
        return nil
    }

    private func longTicketDetail() -> ProgramTicketDetail {
        let paragraph = "The modal keeps the board's dim and blur behind it while the ticket scrolls. "
            + "Each paragraph is long enough to wrap across several lines at the panel's width, "
            + "so the text layout matches a real ticket written by the orchestrator."
        let description = (0..<40).map { "\($0 + 1). \(paragraph)" }.joined(separator: "\n\n")
        let acceptance = (0..<60).map {
            "- [ ] Criterion \($0 + 1) stays readable and reachable while the panel scrolls at full speed."
        }.joined(separator: "\n")
        let item = ProgramStatusItem(
            project: ProgramStatusProject(name: "Relay Runner", path: "/repo/relay-runner"),
            ticketID: "RR-599",
            title: "Modals: remove the dot-matrix backdrop and fix janky scrolling",
            status: Ticket.Status.inProgress.rawValue,
            priority: Ticket.Priority.medium.rawValue,
            executionMode: Ticket.ExecutionMode.implementation.rawValue,
            workerModel: "strong",
            workerEffort: "high",
            workerSizingRationale: "Removes the backdrop and profiles scroll performance inside Workspace modals.",
            workerProviderNotes: "none"
        )
        return ProgramTicketDetail(
            item: item,
            identity: ProgramTicketIdentity(item: item),
            ticket: Ticket(
                id: "RR-599",
                title: item.title ?? "",
                status: .inProgress,
                priority: .medium,
                dependsOn: [],
                runId: 508,
                canceled: false,
                order: 599,
                description: description,
                body: "## Description\n\n\(description)\n\n## Acceptance criteria\n\n\(acceptance)\n"
            ),
            ticketPath: "/repo/relay-runner/.orchestrator/RR-599.md",
            description: description,
            acceptanceCriteria: acceptance,
            imageAttachments: [],
            unavailableMessage: nil
        )
    }

    private func tickets(prefix: String, status: Ticket.Status, count: Int) -> [ProgramStatusItem] {
        (0..<count).map { index in
            ProgramStatusItem(
                project: ProgramStatusProject(name: "relay-runner", path: "/repo/relay-runner"),
                ticketID: "\(prefix)-\(index)",
                title: "Workspace ticket \(index) with card copy \(String(repeating: "detail ", count: index % 5 + 1))",
                status: status.rawValue,
                priority: Ticket.Priority.medium.rawValue
            )
        }
    }

    private func dashboard(
        backlog: [ProgramStatusItem],
        ready: [ProgramStatusItem],
        inProgress: [ProgramStatusItem],
        done: [ProgramStatusItem]
    ) -> ProgramDashboardSnapshot {
        func response(_ query: String, _ items: [ProgramStatusItem]) -> ProgramStatusResponse {
            ProgramStatusResponse(
                query: query, provider: nil, message: "Response.", items: items,
                counts: ProgramStatusCounts(projects: 1, items: items.count)
            )
        }
        return ProgramDashboardSnapshot(
            summary: response("summary", [
                ProgramStatusItem(
                    project: ProgramStatusProject(name: "relay-runner", path: "/repo/relay-runner"),
                    ticketID: nil, title: nil, status: nil, priority: nil, doneTickets: done.count
                ),
            ]),
            backlogWork: response("backlog_lane", backlog),
            readyWork: response("ready_lane", ready),
            inProgressWork: response("in_progress_lane", inProgress),
            doneWork: response("done_lane", done),
            awaitingMerge: response("awaiting_merge", [])
        )
    }
}

@MainActor
private final class ScrollDriver: NSObject {
    static let frames = 360
    /// About 720 points a second at 60 Hz: a brisk trackpad flick.
    static let step: CGFloat = 12

    let scrollView: NSScrollView
    let window: NSWindow
    let maxOffset: CGFloat
    private(set) var work: [Double] = []
    private(set) var intervals: [Double] = []
    /// Main-thread CPU time for each whole frame, tick to tick. Unlike wall
    /// time it barely moves when other processes load the machine.
    private(set) var frameCPU: [Double] = []
    private var lastTimestamp: CFTimeInterval?
    private var lastCPU: UInt64?
    private var frameBudget: Double = 1_000 / 60
    private var direction: CGFloat = 1

    init(scrollView: NSScrollView, window: NSWindow, maxOffset: CGFloat) {
        self.scrollView = scrollView
        self.window = window
        self.maxOffset = maxOffset
    }

    @objc func tick(_ link: CADisplayLink) {
        guard work.count < Self.frames else { return }
        frameBudget = (link.targetTimestamp - link.timestamp) * 1_000
        if let lastTimestamp {
            intervals.append((link.timestamp - lastTimestamp) * 1_000)
        }
        lastTimestamp = link.timestamp
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if let lastCPU {
            frameCPU.append(Double(cpu - lastCPU) / 1_000_000)
        }
        lastCPU = cpu

        let start = CACurrentMediaTime()
        let offset = scrollView.contentView.bounds.origin.y
        if offset + Self.step * direction > maxOffset || offset + Self.step * direction < 0 {
            direction = -direction
        }
        if let cgEvent = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: Int32(-Self.step * direction),
            wheel2: 0,
            wheel3: 0
        ), let event = NSEvent(cgEvent: cgEvent) {
            scrollView.scrollWheel(with: event)
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        work.append((CACurrentMediaTime() - start) * 1_000)
    }

    func report() -> String {
        func percentile(_ values: [Double], _ p: Double) -> Double {
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
        }
        let late = intervals.filter { $0 > frameBudget * 1.5 }.count
        return String(
            format: "budget %.2f ms; main-thread CPU per frame median %.2f ms, p95 %.2f ms; "
                + "main-thread work per frame median %.2f ms, p95 %.2f ms, max %.2f ms; "
                + "frame interval median %.2f ms, p95 %.2f ms, max %.2f ms; %d of %d frames late",
            frameBudget,
            percentile(frameCPU, 0.5), percentile(frameCPU, 0.95),
            percentile(work, 0.5), percentile(work, 0.95), work.max() ?? 0,
            percentile(intervals, 0.5), percentile(intervals, 0.95), intervals.max() ?? 0,
            late, intervals.count
        )
    }
}
