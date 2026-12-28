import XCTest
@testable import relay_runner

/// RR-674: agents keep running during a note on the Mac.
final class NoteBesideAgentsTests: XCTestCase {
    private typealias Note = (status: NotchSessionStatus, label: String?, pinsLabel: Bool)
    private let takingNotes: Note = (.listening, "Taking notes", false)
    private let transcribing: Note = (.working, "Transcribing notes", true)

    private func notch(_ note: Note?, ownsMicrophone: Bool = true, state: OverlayState = .idle,
                       unheard: Int = 0, notice: SessionSwitchNotice? = nil)
        -> (status: NotchSessionStatus, labels: [String], pinsLabel: Bool)? {
        AppState.noteNotchPresentation(note, ownsMicrophone: ownsMicrophone, state: state,
                                       unheardReplies: unheard, notice: notice)
    }

    func testTheNotchTakesTurnsBetweenTheNoteAndAWaitingReply() {
        XCTAssertEqual(notch(takingNotes)?.labels, ["Taking notes"])
        XCTAssertEqual(notch(takingNotes, state: .messageWaiting(preview: "Done"))?.labels,
                       ["Taking notes", "Response ready"])
        // The reply still waits after another turn has replaced the overlay's state.
        XCTAssertEqual(notch(takingNotes, state: .processing, unheard: 1)?.labels, ["Taking notes", "Response ready"])
        XCTAssertEqual(notch(takingNotes, unheard: 1)?.status, .listening, "The glyph stays the note's")
        XCTAssertEqual(notch((.paused, "Paused", false), unheard: 2)?.labels, ["Paused", "Response ready"])
        let saving = notch(transcribing, ownsMicrophone: false, unheard: 1)
        XCTAssertEqual(saving?.labels, ["Transcribing notes", "Response ready"])
        XCTAssertEqual(saving?.pinsLabel, true)
        XCTAssertNil(notch(nil, unheard: 1), "Without a note the session has the notch")
    }

    /// Option pauses the note, so the waiting reply's pill must not offer it for Play.
    func testAWaitingReplyDoesNotOfferOptionDuringANote() {
        for state in [OverlayState.messageWaiting(preview: "Done"), .replayWaiting(preview: "Done")] {
            XCTAssertEqual(OverlayController.waitingActionHint(for: state, duringNote: true), "Finish notes to play")
            XCTAssertEqual(OverlayController.waitingActionHint(for: state)?.hasPrefix("Double tap Option"), true)
        }
        XCTAssertNil(OverlayController.waitingActionHint(for: .idle, duringNote: true))
    }

    func testARefusalAndASwitchShowOverTheNote() {
        XCTAssertEqual(SessionSwitchNotice.finishNotesFirst.label, "Finish notes first")
        XCTAssertEqual(notch(takingNotes, unheard: 1, notice: .finishNotesFirst)?.labels, ["Finish notes first"])
        XCTAssertEqual(notch(takingNotes, notice: .switched(to: "Sky"))?.labels, ["Switched to · Sky"])
    }

    /// Voice works while the note is transcribed or failed to start, so it shows.
    func testVoiceShowsOnceTheNoteHasGivenTheMicrophoneBack() {
        for state in [OverlayState.recording, .speaking, .preparing] {
            XCTAssertNil(notch(transcribing, ownsMicrophone: false, state: state))
            XCTAssertNil(notch((.notWorking, "Note save failed", false), ownsMicrophone: false, state: state))
            XCTAssertEqual(notch(takingNotes, state: state)?.labels, ["Taking notes"])
        }
        XCTAssertEqual(notch(transcribing, ownsMicrophone: false)?.labels, ["Transcribing notes"])
    }

    /// No path of a note ends, stops or restarts an agent, whatever provider
    /// it runs, or takes the speech engine down.
    func testNoNotePathTouchesAgentsOrTheSpeechEngine() throws {
        let source = try appStateSource()
        for start in ["    func startNoteTaker(workingDirectory: String? = nil) -> Bool {",
                      "    private func finishVoiceBeforeNote() async {",
                      "    func stopNoteTaker() {", "    private func cancelNoteTaker() {",
                      "    func resolveInterruptedMeetingNote(", "    func resumeRecoveredMeetingNote() async throws",
                      "    private func performNoteWheelAction(_ action: SessionWheelNoteAction) -> Bool {",
                      "    private func applyMeetingNoteSnapshot("] {
            let body = try body(source, start)
            for call in ["endSession(", "stopPMTab(", "sessionRegistry", "killBridge(", "sttEngine?.stop()", "sttEngine = nil"] {
                XCTAssertFalse(body.contains(call), "\(start) calls \(call)")
            }
        }
        // Starting and switching an agent do not ask about the note.
        for start in ["    func newSession(\n", "    var pmTabUnavailableReason: String? {",
                      "    func selectPMTab(_ contextID: String, showsTerminal: Bool = true) -> Bool {",
                      "    func stopPMTab(_ contextID: String) {",
                      "    private func refreshSessionWheel(_ model: SessionWheelModel) {",
                      "    private var remoteSessionSnapshot: RelaySessionControlHost.Snapshot {"] {
            XCTAssertFalse(try body(source, start).contains("ownsForeground"), start)
        }
    }

    /// The bridge hears of the note before capture starts, and a bridge that
    /// started during the note hears of it before its agent's greeting.
    func testSpeechIsSilentBeforeTheFirstMomentAndBeforeAGreeting() throws {
        let source = try appStateSource()
        let start = try body(source, "    func startNoteTaker(workingDirectory: String? = nil) -> Bool {")
        let task = try XCTUnwrap(start.range(of: "meetingNoteStartTask = task"))
        XCTAssertNotNil(start.range(of: "syncNoteRecording()", range: task.upperBound..<start.endIndex))
        let finish = try XCTUnwrap(start.range(of: "finishVoiceBeforeNote()"))
        XCTAssertNotNil(start.range(of: "coordinator.start(", range: finish.upperBound..<start.endIndex))
        let greeting = try body(source, "    private func sendStartupGreeting(contextID: String, key: String) {")
        let told = try XCTUnwrap(greeting.range(of: "syncNoteRecording(bridgeMayBeNew: true)"))
        XCTAssertNotNil(greeting.range(of: "__GREET__", range: told.upperBound..<greeting.endIndex))
    }

    private func appStateSource() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Sources/relay-runner/App/AppState.swift"),
                          encoding: .utf8)
    }

    private func body(_ source: String, _ start: String) throws -> String {
        let range = try XCTUnwrap(source.range(of: start), start)
        return String(source[range.lowerBound...]).components(separatedBy: "\n    }\n")[0]
    }
}
