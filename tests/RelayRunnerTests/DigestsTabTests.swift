import XCTest
@testable import relay_runner

// RR-627: the Digests tab's models, player, view model and client.

private let timingsJSON = """
{"title": "Tides", "duration": 12.0,
 "turns": [{"speaker": "isabella", "start": 0.0, "end": 3.0},
           {"speaker": "puck", "start": 3.2, "end": 5.0},
           {"speaker": "isabella", "start": 5.2, "end": 8.0},
           {"speaker": "puck", "start": 8.4, "end": 12.0}],
 "chapters": [{"title": "Intro", "turnIndex": 0, "start": 0.0},
              {"title": "Why tides", "turnIndex": 2, "start": 5.2}]}
"""

private let detailJSON = """
{"digest": {"id": "digest-0123456789abcdef0123456789abcdef", "title": "Tides", "source_kind": "url",
 "source_url": "https://www.example.com/tides", "file_name": null,
 "created_at": "2026-12-10T08:54:30.762565+00:00", "updated_at": "2026-12-10T08:59:00+00:00",
 "status": "ready", "progress": null, "error_code": null, "error_message": null,
 "duration": 12.0, "source_truncated": false, "summary": "Why the sea moves.",
 "files": {"digest.md": true}, "folder": "/tmp/d", "audio_path": "/tmp/d/audio.m4a",
 "script": {"title": "Tides", "summary": "Why the sea moves.",
   "dialogue": [{"speaker": "isabella", "text": "Tides follow the moon."},
                {"speaker": "puck", "text": "Wait, the moon?"},
                {"speaker": "isabella", "text": "Gravity pulls the water."},
                {"speaker": "puck", "text": "So that's the takeaway."}],
   "chapters": [{"title": "Intro", "turnIndex": 0}, {"title": "Why tides", "turnIndex": 2}]},
 "timings": \(timingsJSON)}}
"""

private func card(
    _ id: String,
    status: DigestStatus,
    title: String = "Digest",
    progress: String? = nil,
    errorMessage: String? = nil
) -> DigestCard {
    DigestCard(
        id: id, title: title, sourceKind: "text", createdAt: "2026-12-10T08:00:00+00:00",
        status: status, progress: progress, errorMessage: errorMessage
    )
}

private final class FakeEngine: DigestAudioEngine {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval
    var isPlaying = false
    var rate: Float = 1

    init(duration: TimeInterval) { self.duration = duration }

    func play() -> Bool { isPlaying = true; return true }
    func pause() { isPlaying = false }
    func stop() { isPlaying = false }
}

/// A daemon and extractor in memory.
private final class FakeDigests {
    var digests: [DigestCard] = []
    var details: [String: DigestCard] = [:]
    var listError: Error?
    var created: [DigestCreateRequest] = []
    var deleted: [String] = []
    var retried: [String] = []
    var extractError: Error?

    var service: DigestsService {
        DigestsService(
            list: { [unowned self] in
                if let listError { throw listError }
                return digests
            },
            get: { [unowned self] id in
                guard let card = details[id] ?? digests.first(where: { $0.id == id }) else {
                    throw OrchestratorClientError.badStatus(422, #"{"error": "no digest"}"#)
                }
                return card
            },
            create: { [unowned self] request in
                created.append(request)
                let made = DigestCard(
                    id: "digest-new", title: request.title, sourceKind: "text",
                    createdAt: "2026-12-10T09:00:00+00:00", status: .extracted
                )
                digests.insert(made, at: 0)
                return made
            },
            delete: { [unowned self] id in
                deleted.append(id)
                digests.removeAll { $0.id == id }
            },
            retry: { [unowned self] id in
                retried.append(id)
                let again = card(id, status: .extracted)
                digests = digests.map { $0.id == id ? again : $0 }
                return again
            },
            extractLink: { [unowned self] url in
                if let extractError { throw extractError }
                return DigestSource(text: "Article about \(url.host() ?? "")", title: "An article", characterCount: 4_200, wasCut: false)
            },
            extractText: { text in
                DigestSource(text: text, title: "Pasted text", characterCount: text.count, wasCut: false)
            },
            extractFile: { url in
                DigestSource(text: "Report", title: url.deletingPathExtension().lastPathComponent, characterCount: 120_000, wasCut: true)
            }
        )
    }
}

final class DigestModelTests: XCTestCase {
    func testDetailDecodesScriptTimingsAndSource() throws {
        let digest = try JSONDecoder().decode(DigestResponse.self, from: Data(detailJSON.utf8)).digest
        XCTAssertEqual(digest.status, .ready)
        XCTAssertEqual(digest.sourceLabel, "example.com")
        XCTAssertEqual(digest.sourceLink?.absoluteString, "https://www.example.com/tides")
        XCTAssertEqual(digest.audioURL?.path, "/tmp/d/audio.m4a")
        XCTAssertEqual(digest.script?.dialogue.map(\.speakerName), ["Isabella", "Puck", "Isabella", "Puck"])
        XCTAssertEqual(digest.script?.chapters.map(\.turnIndex), [0, 2])
        XCTAssertEqual(digest.timings?.turns.count, 4)
        XCTAssertNil(digest.statusLabel)
        XCTAssertNotNil(ProgramBoardDate.label(iso8601: digest.createdAt), "The daemon's microsecond dates read as dates")
    }

    func testListCardsLeaveTheDetailOut() throws {
        let json = """
        {"digests": [{"id": "digest-1", "title": "", "source_kind": "file", "source_url": null,
          "file_name": "report.pdf", "created_at": "2026-12-10T08:00:00+00:00", "updated_at": "",
          "status": "recording", "progress": "Recording 7 of 18", "error_code": null,
          "error_message": null, "duration": null, "source_truncated": true, "summary": "",
          "files": {}}], "total_count": 1}
        """
        let list = try JSONDecoder().decode(DigestListResponse.self, from: Data(json.utf8))
        let digest = try XCTUnwrap(list.digests.first)
        XCTAssertEqual(list.totalCount, 1)
        XCTAssertEqual(digest.displayTitle, "Untitled digest")
        XCTAssertEqual(digest.sourceLabel, "report.pdf")
        XCTAssertEqual(digest.statusLabel, "Recording 7 of 18")
        XCTAssertNil(digest.script)
        XCTAssertNil(digest.audioURL)
        XCTAssertTrue(digest.status.isInProgress)
    }

    func testStatusLabelsForEachJobState() {
        XCTAssertEqual(card("a", status: .extracted).statusLabel, "Queued")
        XCTAssertEqual(card("a", status: .writingScript, progress: "Writing the script").statusLabel, "Writing the script")
        XCTAssertEqual(card("a", status: .recording).statusLabel, "Recording voices")
        XCTAssertEqual(card("a", status: .failed).statusLabel, "Failed")
        XCTAssertEqual(card("a", status: .failed, errorMessage: "Claude is not signed in.").failureMessage, "Claude is not signed in.")
        XCTAssertNotNil(card("a", status: .failed).failureMessage)
        XCTAssertNil(card("a", status: .ready).failureMessage)
    }

    func testTheCurrentTurnFollowsTheTimings() throws {
        let timings = try JSONDecoder().decode(DigestTimings.self, from: Data(timingsJSON.utf8))
        XCTAssertEqual(timings.turnIndex(at: 0), 0)
        XCTAssertEqual(timings.turnIndex(at: 2.9), 0)
        XCTAssertEqual(timings.turnIndex(at: 3.1), 0, "The pause after a turn keeps it highlighted")
        XCTAssertEqual(timings.turnIndex(at: 3.2), 1)
        XCTAssertEqual(timings.turnIndex(at: 6), 2)
        XCTAssertEqual(timings.turnIndex(at: 8.4), 3)
        XCTAssertEqual(timings.turnIndex(at: 99), 3)
        XCTAssertEqual(timings.chapterIndex(at: 4), 0)
        XCTAssertEqual(timings.chapterIndex(at: 5.2), 1)
        XCTAssertNil(DigestTimings(duration: 0, turns: [], chapters: []).turnIndex(at: 1))
    }

    func testTimesReadAsAClock() {
        XCTAssertEqual(DigestTimeFormat.clock(0), "0:00")
        XCTAssertEqual(DigestTimeFormat.clock(185.7), "3:05")
        XCTAssertEqual(DigestTimeFormat.clock(3_725), "1:02:05")
        XCTAssertEqual(DigestTimeFormat.clock(-4), "0:00")
        XCTAssertEqual(DigestTimeFormat.clock(.nan), "0:00")
    }

    func testCreateRequestsCarryTheirSource() throws {
        let link = DigestCreateRequest(title: "A", source: .link(try XCTUnwrap(URL(string: "https://example.com/a"))), text: "x").payload
        XCTAssertEqual(link["source_kind"] as? String, "url")
        XCTAssertEqual(link["source_url"] as? String, "https://example.com/a")
        let file = DigestCreateRequest(title: "B", source: .file(name: "report.pdf"), text: "y").payload
        XCTAssertEqual(file["source_kind"] as? String, "file")
        XCTAssertEqual(file["file_name"] as? String, "report.pdf")
        let text = DigestCreateRequest(title: "C", source: .text, text: "z").payload
        XCTAssertEqual(text["source_kind"] as? String, "text")
        XCTAssertEqual(text["text"] as? String, "z")
        XCTAssertNil(text["source_url"])
    }

    func testClientRequestsUseTheDigestRoutes() throws {
        let list = try XCTUnwrap(OrchestratorClient.digestListRequest(port: 7634))
        XCTAssertEqual(list.httpMethod, "GET")
        XCTAssertEqual(list.url?.path, "/v1/artifacts/digests")
        let get = try XCTUnwrap(OrchestratorClient.digestRequest("digest-abc", port: 7634))
        XCTAssertEqual(get.url?.path, "/v1/artifacts/digests/digest-abc")
        let create = try XCTUnwrap(OrchestratorClient.digestCreateRequest(
            DigestCreateRequest(title: "T", source: .text, text: "Body"), port: 7634
        ))
        XCTAssertEqual(create.httpMethod, "POST")
        XCTAssertEqual(create.url?.path, "/v1/artifacts/digests/create")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(create.httpBody)) as? [String: Any])
        XCTAssertEqual(body["title"] as? String, "T")
        XCTAssertEqual(body["text"] as? String, "Body")
        for action in ["delete", "retry"] {
            let request = try XCTUnwrap(OrchestratorClient.digestActionRequest("digest-abc", action: action, port: 7634))
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/artifacts/digests/digest-abc/\(action)")
        }
    }
}

// RR-628: asking about a digest or the whole library.
@MainActor
final class DigestChatTests: XCTestCase {
    func testTheLibraryAndEachDigestKeepSeparateConversations() async {
        var asked: [(DigestChatScope, [NoteChatMessage])] = []
        var service = FakeDigests().service
        service.chat = { scope, messages in
            asked.append((scope, messages))
            return "answer \(messages.count)"
        }
        let model = DigestsViewModel(service: service)
        let one = DigestChatScope.digest(id: "digest-1")

        model.chat.setDraft("Across everything?", for: .digestLibrary)
        await model.chat.send(in: .digestLibrary)?.value
        model.chat.setDraft("About this one?", for: one)
        await model.chat.send(in: one)?.value
        model.chat.setDraft("And more?", for: one)
        await model.chat.send(in: one)?.value

        XCTAssertEqual(model.chat.conversation(for: .digestLibrary).messages.map(\.text), ["Across everything?", "answer 1"])
        XCTAssertEqual(model.chat.conversation(for: one).messages.map(\.text), ["About this one?", "answer 1", "And more?", "answer 3"])
        XCTAssertEqual(asked.map(\.0), [.digestLibrary, one, one])
        XCTAssertEqual(asked.last?.1.map(\.role), [.user, .assistant, .user])
    }

    func testChatRequestsUseTheDigestChatRoute() throws {
        let messages = [
            NoteChatMessage(role: .user, text: "Hi"),
            NoteChatMessage(role: .assistant, text: "Hello"),
            NoteChatMessage(role: .user, text: "Why tides?"),
        ]
        let request = try XCTUnwrap(OrchestratorClient.digestChatRequest(digest: "digest-abc", messages: messages, port: 7634))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/v1/artifacts/digests/chat")
        XCTAssertGreaterThan(request.timeoutInterval, 120)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["digest"] as? String, "digest-abc")
        XCTAssertFalse((body["request_id"] as? String ?? "").isEmpty)
        XCTAssertNil(body["repo_path"], "The digest library is personal: no project scope")
        XCTAssertEqual(body["messages"] as? [[String: String]], [
            ["role": "user", "text": "Hi"],
            ["role": "assistant", "text": "Hello"],
            ["role": "user", "text": "Why tides?"],
        ])

        let library = try XCTUnwrap(OrchestratorClient.digestChatRequest(digest: nil, messages: [messages[0]], port: 7634))
        let libraryBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(library.httpBody)) as? [String: Any])
        XCTAssertNil(libraryBody["digest"])

        let response = try JSONDecoder().decode(
            OrchestratorClient.DigestChatResponse.self,
            from: Data(#"{"reply": "Gravity.", "digest_ids": ["digest-abc"]}"#.utf8)
        )
        XCTAssertEqual(response, OrchestratorClient.DigestChatResponse(reply: "Gravity.", digestIDs: ["digest-abc"]))
    }
}

@MainActor
final class DigestPlayerTests: XCTestCase {
    private var engine: FakeEngine!
    private var player: DigestPlayer!
    private var timings: DigestTimings!

    override func setUp() async throws {
        let engine = FakeEngine(duration: 12)
        self.engine = engine
        player = DigestPlayer(makeEngine: { _ in engine }, schedulesTicks: false)
        timings = try JSONDecoder().decode(DigestTimings.self, from: Data(timingsJSON.utf8))
        player.load(digestID: "digest-1", audioURL: URL(fileURLWithPath: "/tmp/a.m4a"), timings: timings)
    }

    func testPlaybackHighlightsTheTurnBeingSpoken() {
        XCTAssertEqual(player.duration, 12)
        XCTAssertEqual(player.currentTurnIndex, 0)
        player.play()
        XCTAssertTrue(player.isPlaying)
        engine.currentTime = 5.5
        player.tick()
        XCTAssertEqual(player.currentTime, 5.5)
        XCTAssertEqual(player.currentTurnIndex, 2)
        XCTAssertEqual(player.currentChapterIndex, 1)
        XCTAssertEqual(player.remaining, 6.5, accuracy: 0.001)
    }

    func testClickingATurnOrChapterSeeksToItsStart() {
        player.seek(toTurn: 1)
        XCTAssertEqual(engine.currentTime, 3.2)
        XCTAssertEqual(player.currentTurnIndex, 1)
        player.seek(toChapter: 1)
        XCTAssertEqual(engine.currentTime, 5.2)
        XCTAssertEqual(player.currentTurnIndex, 2)
        player.seek(toTurn: 99)
        XCTAssertEqual(engine.currentTime, 5.2, "A turn that isn't there is ignored")
    }

    func testSkipsStayInsideTheRecording() {
        player.skip(by: DigestPlayer.skipInterval)
        XCTAssertEqual(player.currentTime, 12)
        player.skip(by: -DigestPlayer.skipInterval)
        XCTAssertEqual(player.currentTime, 0)
        player.seek(to: 4)
        player.skip(by: -DigestPlayer.skipInterval)
        XCTAssertEqual(engine.currentTime, 0)
    }

    func testSpeedSetsTheRate() {
        player.setSpeed(.fast)
        XCTAssertEqual(engine.rate, 1.5)
        player.play()
        XCTAssertEqual(engine.rate, 1.5)
        XCTAssertEqual(DigestPlaybackSpeed.allCases.map(\.label), ["1×", "1.25×", "1.5×", "2×"])
    }

    func testTheEndStopsPlaybackAndPlayStartsAgain() {
        player.play()
        engine.currentTime = 12
        engine.isPlaying = false
        player.tick()
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTime, 12)
        player.play()
        XCTAssertEqual(engine.currentTime, 0, "Play at the end starts from the top")
        XCTAssertTrue(player.isPlaying)
    }

    func testReloadingTheSameDigestKeepsItPlaying() {
        player.play()
        engine.currentTime = 6
        player.tick()
        player.load(digestID: "digest-1", audioURL: URL(fileURLWithPath: "/tmp/a.m4a"), timings: timings)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.currentTime, 6)
        player.unload()
        XCTAssertNil(player.digestID)
        XCTAssertFalse(engine.isPlaying)
        XCTAssertFalse(player.isPlaying)
    }

    func testAnUnreadableFileSaysSo() {
        struct Unreadable: Error {}
        let player = DigestPlayer(makeEngine: { _ in throw Unreadable() }, schedulesTicks: false)
        player.load(digestID: "digest-2", audioURL: URL(fileURLWithPath: "/tmp/b.m4a"), timings: nil)
        XCTAssertNotNil(player.errorMessage)
        player.play()
        XCTAssertFalse(player.isPlaying)
    }
}

@MainActor
final class DigestsViewModelTests: XCTestCase {
    private var fake: FakeDigests!
    private var engine: FakeEngine!
    private var model: DigestsViewModel!

    override func setUp() async throws {
        fake = FakeDigests()
        let engine = FakeEngine(duration: 12)
        self.engine = engine
        model = DigestsViewModel(
            service: fake.service,
            player: DigestPlayer(makeEngine: { _ in engine }, schedulesTicks: false)
        )
    }

    private func readyDetail() throws -> DigestCard {
        try JSONDecoder().decode(DigestResponse.self, from: Data(detailJSON.utf8)).digest
    }

    func testTheListLoadsAndRefreshesQuicklyWhileAJobRuns() async {
        XCTAssertFalse(model.loaded, "A skeleton shows until the first fetch")
        fake.digests = [card("digest-a", status: .ready)]
        await model.refresh()
        XCTAssertTrue(model.loaded)
        XCTAssertFalse(model.hasRunningJobs)
        XCTAssertEqual(model.refreshInterval, DigestsViewModel.idleRefreshInterval)

        fake.digests.insert(card("digest-b", status: .recording, progress: "Recording 7 of 18"), at: 0)
        await model.refresh()
        XCTAssertTrue(model.hasRunningJobs)
        XCTAssertEqual(model.refreshInterval, DigestsViewModel.busyRefreshInterval)
        XCTAssertEqual(model.items.first?.statusLabel, "Recording 7 of 18")
    }

    /// RR-629: the session wheel's Play / Pause. Hidden with nothing to play;
    /// otherwise it starts the newest ready digest, then toggles whatever the
    /// player holds.
    func testWheelPlaybackStartsTheNewestReadyDigestThenTogglesThePlayer() async {
        XCTAssertEqual(model.wheelPlayback, .none)
        XCTAssertFalse(model.toggleWheelPlayback(), "Nothing to play")
        let older = DigestCard(id: "digest-old", title: "Old", sourceKind: "text",
                               createdAt: "2026-12-09T08:00:00+00:00", status: .ready, audioPath: "/tmp/old.m4a")
        let newer = DigestCard(id: "digest-new", title: "New", sourceKind: "text",
                               createdAt: "2026-12-10T07:00:00+00:00", status: .ready, audioPath: "/tmp/new.m4a")
        fake.digests = [card("digest-making", status: .recording), older, newer]
        await model.refresh()
        XCTAssertEqual(model.latestPlayableDigest?.id, "digest-new", "A digest still recording has no audio")
        XCTAssertEqual(model.wheelPlayback, .ready)

        XCTAssertTrue(model.toggleWheelPlayback())
        XCTAssertEqual(model.player.digestID, "digest-new")
        XCTAssertTrue(engine.isPlaying)
        XCTAssertEqual(model.wheelPlayback, .playing)
        XCTAssertTrue(model.toggleWheelPlayback())
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(model.wheelPlayback, .paused)

        // The digest in the player wins over the newest one.
        model.player.load(digestID: "digest-old", audioURL: URL(fileURLWithPath: "/tmp/old.m4a"), timings: nil)
        XCTAssertTrue(model.toggleWheelPlayback())
        XCTAssertEqual(model.player.digestID, "digest-old")
        XCTAssertEqual(model.wheelPlayback, .playing)

        // Stop ends playback and empties the player; Play then starts over.
        model.stopWheelPlayback()
        XCTAssertNil(model.player.digestID)
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(model.wheelPlayback, .ready)
    }

    /// RR-629: the wheel can open before the tab has, so it loads the library once.
    func testTheWheelLoadsTheLibraryWhenTheTabHasNot() async {
        fake.digests = [DigestCard(id: "digest-a", title: "A", sourceKind: "text",
                                   createdAt: "2026-12-10T07:00:00+00:00", status: .ready, audioPath: "/tmp/a.m4a")]
        model.loadIfNeeded()
        model.loadIfNeeded()
        for _ in 0..<200 where !model.loaded { await Task.yield() }
        XCTAssertTrue(model.loaded)
        XCTAssertEqual(model.wheelPlayback, .ready)
        fake.digests = []
        model.loadIfNeeded()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(model.items.count, 1, "Once loaded, the tab's own refresh keeps the list")
    }

    func testAFailedLoadShowsAMessageAndLeavesTheSkeleton() async {
        fake.listError = URLError(.cannotConnectToHost)
        await model.refresh()
        XCTAssertTrue(model.loaded)
        XCTAssertNotNil(model.loadErrorMessage)
        fake.listError = nil
        await model.refresh()
        XCTAssertNil(model.loadErrorMessage)
    }

    func testRetryRecoversAFailedDigest() async {
        fake.digests = [card("digest-f", status: .failed, errorMessage: "Recording the audio failed.")]
        await model.refresh()
        XCTAssertEqual(model.items.first?.statusLabel, "Failed")
        await model.retry("digest-f")
        XCTAssertEqual(fake.retried, ["digest-f"])
        XCTAssertEqual(model.items.first?.status, .extracted)
        XCTAssertTrue(model.hasRunningJobs, "The retried job polls again")
    }

    func testSearchMatchesTitlesSummariesAndSources() async {
        fake.digests = [card("digest-a", status: .ready, title: "Tides"), card("digest-b", status: .ready, title: "Orbits")]
        await model.refresh()
        model.query = "tid"
        XCTAssertEqual(model.visibleItems.map(\.id), ["digest-a"])
        model.query = "pasted"
        XCTAssertEqual(model.visibleItems.count, 2)
        model.query = ""
        XCTAssertEqual(model.visibleItems.count, 2)
    }

    func testOpeningAReadyDigestLoadsItsAudioAndDeletingStopsIt() async throws {
        let detail = try readyDetail()
        fake.digests = [card(detail.id, status: .ready)]
        fake.details[detail.id] = detail
        await model.refresh()
        model.open(detail.id)
        XCTAssertEqual(model.selectedID, detail.id)
        await model.loadDetail(detail.id)
        XCTAssertEqual(model.detail?.script?.dialogue.count, 4)
        XCTAssertEqual(model.player.digestID, detail.id)
        model.player.play()
        XCTAssertTrue(engine.isPlaying)

        await model.delete(detail.id)
        XCTAssertEqual(fake.deleted, [detail.id])
        XCTAssertNil(model.player.digestID, "Deleting a digest stops its audio")
        XCTAssertFalse(engine.isPlaying)
        XCTAssertNil(model.selectedID)
        XCTAssertTrue(model.items.isEmpty)
    }

    func testPlaybackContinuesWhileAnotherDigestIsOpen() async throws {
        let detail = try readyDetail()
        fake.digests = [card(detail.id, status: .ready), card("digest-b", status: .recording)]
        fake.details[detail.id] = detail
        await model.refresh()
        model.open(detail.id)
        await model.loadDetail(detail.id)
        model.player.play()
        model.open("digest-b")
        await model.loadDetail("digest-b")
        XCTAssertEqual(model.player.digestID, detail.id)
        XCTAssertTrue(model.player.isPlaying)
    }

    func testOpeningAnotherReadyDigestLeavesThePlayingOneUntilChosen() async throws {
        let detail = try readyDetail()
        let other = DigestCard(
            id: "digest-other", title: "Other", sourceKind: "text", createdAt: "2026-12-10T08:00:00+00:00",
            status: .ready, duration: 12, audioPath: "/tmp/other.m4a", timings: detail.timings
        )
        fake.digests = [card(detail.id, status: .ready), other]
        fake.details[detail.id] = detail
        await model.refresh()
        model.open(detail.id)
        await model.loadDetail(detail.id)
        model.player.play()

        model.open(other.id)
        await model.loadDetail(other.id)
        XCTAssertEqual(model.player.digestID, detail.id, "Opening a digest doesn't cut off the one playing")
        XCTAssertTrue(model.player.isPlaying)

        model.playOpenDigest()
        XCTAssertEqual(model.player.digestID, other.id)
        XCTAssertTrue(model.player.isPlaying)
    }

    func testTheOpenDigestFollowsItsJobUntilReady() async throws {
        let detail = try readyDetail()
        fake.digests = [card(detail.id, status: .recording, progress: "Recording 2 of 4")]
        await model.refresh()
        model.open(detail.id)
        await model.loadDetail(detail.id)
        XCTAssertNil(model.player.digestID)

        fake.digests = [card(detail.id, status: .ready)]
        fake.details[detail.id] = detail
        await model.refresh()
        XCTAssertEqual(model.detail?.status, .ready)
        XCTAssertEqual(model.player.digestID, detail.id, "The audio loads once it is recorded")
    }

    func testADigestDeletedElsewhereCloses() async {
        fake.digests = [card("digest-a", status: .ready)]
        await model.refresh()
        model.open("digest-a")
        await model.loadDetail("digest-a")
        fake.digests = []
        await model.refresh()
        XCTAssertNil(model.selectedID)
        XCTAssertNil(model.detail)
    }

    func testALinkIsReadThenMadeIntoADigest() async throws {
        model.beginComposer()
        XCTAssertFalse(try XCTUnwrap(model.composer).canExtract)
        model.composer?.link = "example.com/article"
        XCTAssertEqual(model.composer?.linkURL?.absoluteString, "https://example.com/article")
        await model.extract()
        let state = try XCTUnwrap(model.composer)
        XCTAssertEqual(state.extracted?.title, "An article")
        XCTAssertEqual(state.extractedLengthLabel, "4,200 characters")
        XCTAssertTrue(state.canCreate)

        await model.create()
        XCTAssertNil(model.composer)
        let request = try XCTUnwrap(fake.created.first)
        XCTAssertEqual(request.source, .link(try XCTUnwrap(URL(string: "https://example.com/article"))))
        XCTAssertEqual(request.title, "An article")
        XCTAssertEqual(model.selectedID, "digest-new")
        XCTAssertEqual(model.items.first?.id, "digest-new")
        XCTAssertTrue(model.hasRunningJobs)
    }

    func testPastedTextAndFilesMakeDigestsToo() async throws {
        model.beginComposer()
        model.setComposerMode(.text)
        model.composer?.text = "Some notes worth hearing."
        await model.extract()
        await model.create()
        XCTAssertEqual(fake.created.last?.source, .text)
        XCTAssertEqual(fake.created.last?.text, "Some notes worth hearing.")

        model.beginComposer()
        await model.chooseFile(URL(fileURLWithPath: "/tmp/report.pdf"))
        let state = try XCTUnwrap(model.composer)
        XCTAssertEqual(state.mode, .file)
        XCTAssertEqual(state.extractedLengthLabel, "120,000 characters, cut from a longer source")
        await model.create()
        XCTAssertEqual(fake.created.last?.source, .file(name: "report.pdf"))
    }

    func testExtractionErrorsShowInlineAndEditingClearsThem() async throws {
        fake.extractError = DigestSourceError.paywalled
        model.beginComposer()
        model.composer?.link = "https://example.com/paid"
        await model.extract()
        let message = try XCTUnwrap(model.composer?.errorMessage)
        XCTAssertEqual(message, DigestSourceError.paywalled.errorDescription)
        XCTAssertFalse(try XCTUnwrap(model.composer).canCreate)
        model.composerSourceChanged()
        XCTAssertNil(model.composer?.errorMessage)
    }

    func testEditingTheSourceDropsWhatWasReadButRewritingItDoesNot() async {
        model.beginComposer()
        model.setComposerLink("https://example.com/a")
        await model.extract()
        model.setComposerLink("https://example.com/a")
        XCTAssertNotNil(model.composer?.extracted, "A focused field writing its own text back keeps the result")
        model.setComposerLink("https://example.com/b")
        XCTAssertNil(model.composer?.extracted)
    }

    func testSwitchingSourceDropsWhatWasRead() async {
        model.beginComposer()
        model.composer?.link = "https://example.com/a"
        await model.extract()
        XCTAssertNotNil(model.composer?.extracted)
        model.setComposerMode(.text)
        XCTAssertNil(model.composer?.extracted)
        XCTAssertNil(model.composer?.createRequest)
    }
}

final class DigestsTabSourceTests: XCTestCase {
    func testTheDigestsTabFollowsNotesAndReusesItsLayout() throws {
        XCTAssertEqual(WorkspaceTab.digests.title, "Digests")
        XCTAssertTrue(WorkspaceTab.digests.requiresKeyWindow, "Search and the composer take typing")
        XCTAssertEqual(
            WorkspaceViewModel.availableTabs(showsWorkTab: false, showsTerminalTab: false, showsSettingsTab: false),
            [.notes, .digests]
        )
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: root.appendingPathComponent("Sources/relay-runner/Digests/DigestsTabView.swift"), encoding: .utf8)
        XCTAssertTrue(view.contains("BoardSurfaceLayout.boardColumnWidth(rowWidth: geometry.size.width)"),
                      "The list is as wide as the Projects panel, as on Notes")
        XCTAssertTrue(view.contains("SkeletonLoader(layout: .digests"))
        XCTAssertTrue(view.contains("scope: .digestLibrary"), "With no digest open the chat covers the library")
        XCTAssertTrue(view.contains("scope: .digest(id: digest.id)"), "An open digest's chat covers that digest")
    }
}
