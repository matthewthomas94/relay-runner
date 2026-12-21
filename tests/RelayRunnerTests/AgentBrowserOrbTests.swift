import AppKit
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-651: with no page, the Agents browser shows its agent's live orb on
/// black. A page replaces it; a cleared address brings it back; back and
/// forward treat it as the starting page.
@MainActor
final class AgentBrowserOrbTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var pageURL: URL!

    override func setUpWithError() throws {
        suiteName = "AgentBrowserOrbTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        pageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rr651-\(UUID().uuidString).html")
        try "<html><body>artifact</body></html>".write(to: pageURL, atomically: true, encoding: .utf8)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: pageURL)
    }

    func testTheOrbStandsForNoPageAndTheAddressStaysEmptyWhileItShows() {
        XCTAssertTrue(AgentBrowser.showsAgent(nil), "No page has opened")
        XCTAssertTrue(AgentBrowser.showsAgent(AgentBrowser.agentPage))
        XCTAssertFalse(AgentBrowser.showsAgent(URL(string: "https://example.com")!))
        XCTAssertEqual(AgentBrowser.address(nil), "")
        XCTAssertEqual(AgentBrowser.address(AgentBrowser.agentPage), "")
        XCTAssertEqual(AgentBrowser.address(URL(fileURLWithPath: "/tmp/a.html")), "/tmp/a.html")
        let browser = AgentBrowser(defaults: defaults)
        XCTAssertTrue(browser.showsAgent, "A new pane shows the agent")
    }

    func testAPageReplacesTheOrbAndAClearedAddressBringsItBackAsTheStartingPage() throws {
        let browser = AgentBrowser(defaults: defaults)
        let (window, hosting) = host(AgentBrowserPane(browser: browser, agent: .george))
        defer { window.close() }
        waitUntil { browser.url == AgentBrowser.agentPage }
        XCTAssertTrue(browser.showsAgent)
        XCTAssertNotNil(orb(in: hosting), "The orb shows in a new pane")
        XCTAssertTrue(try XCTUnwrap(orb(in: hosting)).isAnimationRunning)

        browser.open(pageURL)
        waitUntil { browser.url == self.pageURL && !browser.isLoading }
        XCTAssertFalse(browser.showsAgent)
        XCTAssertEqual(browser.address, pageURL.path)
        XCTAssertEqual(defaults.string(forKey: AgentBrowser.lastURLKey), pageURL.absoluteString)
        waitUntil { self.orb(in: hosting) == nil }
        XCTAssertNil(orb(in: hosting), "A page unmounts the orb, so it draws nothing")
        XCTAssertTrue(browser.canGoBack, "The orb is the starting page")

        browser.goBack()
        waitUntil { browser.showsAgent }
        XCTAssertEqual(browser.address, "")
        waitUntil { browser.canGoForward }
        browser.goForward()
        waitUntil { browser.url == self.pageURL && !browser.isLoading }

        // Clearing the address and pressing Return brings the agent back.
        browser.open(typed: "  ")
        waitUntil { browser.showsAgent && !browser.isLoading }
        XCTAssertEqual(browser.address, "")
        XCTAssertNil(defaults.string(forKey: AgentBrowser.lastURLKey), "Only a page is restored at launch")
        waitUntil { self.orb(in: hosting) != nil }
        XCTAssertNotNil(orb(in: hosting))
        waitUntil { browser.canGoBack }
        browser.goBack()
        waitUntil { browser.url == self.pageURL && !browser.isLoading }
        XCTAssertFalse(browser.showsAgent, "Back returns to the page the orb replaced")
    }

    func testAPageOpenBeforeStaysWhenTheSessionResumes() {
        defaults.set(pageURL.absoluteString, forKey: AgentBrowser.lastURLKey)
        let browser = AgentBrowser(defaults: defaults)
        _ = browser.webView
        waitUntil { browser.url == self.pageURL }
        XCTAssertFalse(browser.showsAgent)
    }

    /// The first page an agent opens after a launch shows, even a web address
    /// when the restored page was a file: WebKit kept the file it was still
    /// loading, so a new artifact link left the old artifact on screen
    /// (user, 2026-12-21).
    func testTheFirstPageOpenedAfterALaunchReplacesTheRestoredFile() throws {
        let server = try LocalDownloadServer(body: Data("<html><body>new artifact</body></html>".utf8))
        defer { server.stop() }
        let web = server.url(path: "/artifact")
        defaults.set(pageURL.absoluteString, forKey: AgentBrowser.lastURLKey)
        let browser = AgentBrowser(defaults: defaults)
        browser.open(web)
        waitUntil { browser.url == web && !browser.isLoading }
        XCTAssertEqual(browser.url, web)
        XCTAssertEqual(defaults.string(forKey: AgentBrowser.lastURLKey), web.absoluteString)
    }

    /// Every agent has its own browser and its own page (user, 2026-12-20),
    /// none of them loading WebKit until its pane shows.
    func testEachAgentHasItsOwnBrowserAndPage() {
        XCTAssertTrue(AgentBrowser.of(.puck) === AgentBrowser.of(.puck))
        XCTAssertFalse(AgentBrowser.of(.puck) === AgentBrowser.of(.sky))
        XCTAssertNotEqual(AgentBrowser.pageKey(.puck), AgentBrowser.pageKey(.sky))

        let puck = AgentBrowser(defaults: defaults, lastURLKey: AgentBrowser.pageKey(.puck))
        let sky = AgentBrowser(defaults: defaults, lastURLKey: AgentBrowser.pageKey(.sky))
        puck.open(pageURL)
        waitUntil { puck.url == self.pageURL && !puck.isLoading }
        XCTAssertEqual(defaults.string(forKey: AgentBrowser.pageKey(.puck)), pageURL.absoluteString)
        XCTAssertNil(defaults.string(forKey: AgentBrowser.pageKey(.sky)), "Sky's browser keeps its own page")
        XCTAssertTrue(sky.showsAgent)
        XCTAssertNil(sky.url, "Sky's browser made no web view")
    }

    /// Each agent's pane shows its own agent: the orb is rebuilt for the
    /// agent whose tab shows.
    func testEachAgentsPaneShowsItsOwnOrb() throws {
        let browser = AgentBrowser(defaults: defaults)
        let (window, hosting) = host(AgentBrowserPane(browser: browser, agent: .puck))
        defer { window.close() }
        waitUntil { self.orb(in: hosting) != nil }
        let puck = try XCTUnwrap(orb(in: hosting))
        hosting.rootView = AnyView(AgentBrowserPane(browser: browser, agent: .sky).frame(width: 900, height: 700))
        waitUntil { self.orb(in: hosting).map { $0 !== puck } ?? false }
        XCTAssertFalse(puck.isAnimationRunning, "The other agent's orb stopped")
    }

    /// The draft's large orb: 0.62 of the pane's shorter side, centred, and
    /// the cursor's offset divided by 2.2 as there.
    func testThePaneOrbIsLargeAndCentredAndTurnsToTheCursorAsInTheDraft() throws {
        let size = CGSize(width: 900, height: 700)
        let fit = ParticleFieldRenderer.OrbFit.pane
        XCTAssertEqual(fit.side(in: size), 700 * 0.62, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.OrbFit.card.side(in: CGSize(width: 200, height: 350)), 172)

        let host = NSView(frame: CGRect(origin: .zero, size: size))
        host.wantsLayer = true
        let renderer = ParticleFieldRenderer(coverage: .agentOrb, orbFit: .pane)
        renderer.attach(to: host)
        renderer.layoutInBounds(host.bounds, backingScale: 1)
        renderer.transition(to: .idle, reduceMotion: true)
        defer { renderer.transition(to: nil) }
        let image = try XCTUnwrap(renderer.renderedParticleImage)
        let lit = try litBounds(image)
        XCTAssertEqual(lit.midX, size.width / 2, accuracy: size.width * 0.04)
        XCTAssertEqual(lit.midY, size.height / 2, accuracy: size.width * 0.04)
        XCTAssertGreaterThan(lit.width, fit.side(in: size) * 0.6)
        XCTAssertLessThan(lit.width, fit.side(in: size))

        let half = Double(fit.side(in: size)) / 2
        let right = SettingsAgentParticleHostView.cursorOffset(CGPoint(x: 450 + half, y: 350), in: size, fit: fit)
        XCTAssertEqual(right.dx, 1 / 2.2, accuracy: 0.0001)
        XCTAssertEqual(right.dy, 0, accuracy: 0.0001)
    }

    /// Reduce Motion gives a still orb; a hidden window draws nothing.
    func testThePaneOrbIsStillWithReduceMotionAndStopsInAHiddenWindow() {
        let orb = SettingsAgentParticleHostView(fit: .pane, agent: .isabella, tracksCursor: true)
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 900, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = orb
        defer { orb.stop(); window.close() }
        window.orderFront(nil)
        orb.update(theme: .idle, reduceMotion: false)
        XCTAssertTrue(orb.isAnimationRunning)
        orb.update(theme: .idle, reduceMotion: true)
        XCTAssertFalse(orb.isAnimationRunning, "Reduce Motion: one still frame")
        orb.update(theme: .idle, reduceMotion: false)
        window.orderOut(nil)
        orb.update(theme: .idle, reduceMotion: false)
        XCTAssertFalse(orb.isAnimationRunning)
    }

    /// The largest orb in the app: its side is capped, so its cost is
    /// bounded however large the pane. Each frame's march and drawing is
    /// measured and reported; this debug build is unoptimised, so the time
    /// is printed, not held to the 30 fps budget the release build meets.
    func testFrameTimeOfTheOrbFillingALargePane() throws {
        let fit = ParticleFieldRenderer.OrbFit.pane
        XCTAssertEqual(fit.side(in: CGSize(width: 600, height: 500)), 310, accuracy: 0.001)
        XCTAssertEqual(fit.side(in: CGSize(width: 2000, height: 1300)), fit.maxSide, "Capped in a large pane")
        XCTAssertEqual(ParticleFieldRenderer.OrbFit.card.maxSide, .infinity, "Cards are unchanged")
        for size in [CGSize(width: 900, height: 700), CGSize(width: 2000, height: 1300)] {
            let host = NSView(frame: CGRect(origin: .zero, size: size))
            host.wantsLayer = true
            let renderer = ParticleFieldRenderer(coverage: .agentOrb, orbFit: fit)
            renderer.attach(to: host)
            renderer.layoutInBounds(host.bounds, backingScale: 2)
            renderer.setOrbActivity(.responding)
            renderer.transition(to: .idle, reduceMotion: false, now: 0)
            defer { renderer.transition(to: nil) }
            let frames = 10
            let start = CACurrentMediaTime()
            for i in 0..<frames { renderer.renderFrame(at: 1 + Double(i) / 30) }
            let perFrame = (CACurrentMediaTime() - start) / Double(frames)
            print("RR-651 pane orb \(Int(size.width))x\(Int(size.height)) (orb \(Int(fit.side(in: size))) pt), debug build: \(String(format: "%.1f", perFrame * 1000)) ms/frame")
            XCTAssertNotNil(renderer.renderedParticleImage)
        }
    }

    // MARK: Helpers

    private func host(_ pane: AgentBrowserPane) -> (NSWindow, NSHostingView<AnyView>) {
        let hosting = NSHostingView(rootView: AnyView(pane.frame(width: 900, height: 700)))
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 900, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    private func orb(in view: NSView) -> SettingsAgentParticleHostView? {
        if let orb = view as? SettingsAgentParticleHostView { return orb }
        for subview in view.subviews {
            if let orb = orb(in: subview) { return orb }
        }
        return nil
    }

    private func waitUntil(timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line,
                      until condition: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), "Timed out", file: file, line: line)
    }

    private func litBounds(_ image: CGImage) throws -> CGRect {
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
        for y in 0..<image.height {
            for x in 0..<image.width where data[y * image.bytesPerRow + x * 4 + 3] > 16 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        XCTAssertLessThan(minX, maxX)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
