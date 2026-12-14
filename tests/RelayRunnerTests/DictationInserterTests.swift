import AppKit
import XCTest
@testable import relay_runner

/// RR-640: a finished dictation is typed at the cursor through Accessibility,
/// pasted when the field refuses, and copied when there is nowhere to type.
final class DictationInserterTests: XCTestCase {
    /// An in-memory clipboard with NSPasteboard's change counting.
    private final class Clipboard {
        var items: DictationInserter.Pasteboard.Snapshot = []
        var changes = 0
        var string: String? {
            items.first?.first { $0.0 == .string }.flatMap { String(data: $0.1, encoding: .utf8) }
        }

        var pasteboard: DictationInserter.Pasteboard {
            DictationInserter.Pasteboard(
                snapshot: { self.items },
                restore: { self.items = $0; self.changes += 1 },
                writeString: { self.items = [[(.string, Data($0.utf8))]]; self.changes += 1 },
                changeCount: { self.changes }
            )
        }
    }

    private var clipboard: Clipboard!
    private var trusted = true
    private var field: DictationInserter.Field?
    private var pastes = 0
    private var pendingRestore: (() -> Void)?

    override func setUp() {
        super.setUp()
        clipboard = Clipboard()
        clipboard.items = [[(.string, Data("previous".utf8)), (.rtf, Data("{rtf}".utf8))]]
        trusted = true
        field = nil
        pastes = 0
        pendingRestore = nil
    }

    private var inserter: DictationInserter {
        DictationInserter(
            accessibilityTrusted: { self.trusted },
            focusedField: { self.field },
            pasteboard: clipboard.pasteboard,
            postPaste: { self.pastes += 1; return true },
            afterPaste: { self.pendingRestore = $0 }
        )
    }

    func testAccessibilityInsertsAtTheCursorWithoutTouchingTheClipboard() {
        var inserted: [String] = []
        field = DictationInserter.Field(insertSelectedText: { inserted.append($0); return true })

        XCTAssertEqual(inserter.insert("hello world"), .typed)

        XCTAssertEqual(inserted, ["hello world"])
        XCTAssertEqual(pastes, 0)
        XCTAssertEqual(clipboard.string, "previous")
        XCTAssertEqual(clipboard.changes, 0)
    }

    func testPasteFallbackRestoresThePreviousClipboard() {
        field = DictationInserter.Field(insertSelectedText: { _ in false })

        XCTAssertEqual(inserter.insert("hello world"), .typed)

        XCTAssertEqual(pastes, 1, "Command-V is posted once; nothing else is pressed")
        XCTAssertEqual(clipboard.string, "hello world", "the dictation is on the clipboard while it pastes")
        let restore = try? XCTUnwrap(pendingRestore)
        restore?()
        XCTAssertEqual(clipboard.items.count, 1)
        XCTAssertEqual(clipboard.items[0].map(\.0), [.string, .rtf])
        XCTAssertEqual(clipboard.string, "previous")
    }

    func testPasteFallbackLeavesAClipboardChangedMeanwhile() {
        field = DictationInserter.Field(insertSelectedText: { _ in false })
        XCTAssertEqual(inserter.insert("hello world"), .typed)
        clipboard.pasteboard.writeString("copied by the user")
        pendingRestore?()
        XCTAssertEqual(clipboard.string, "copied by the user")
    }

    func testNoFocusedFieldCopiesTheTextAndSaysSo() {
        field = nil

        let outcome = inserter.insert("hello world")

        XCTAssertEqual(outcome, .copiedNoTextField)
        XCTAssertEqual(outcome.pillTitle, "Copied: no text field")
        XCTAssertEqual(clipboard.string, "hello world")
        XCTAssertEqual(pastes, 0)
        XCTAssertNil(pendingRestore, "a copy is not put back")
    }

    func testMissingAccessibilityCopiesAndPointsToPermissions() {
        trusted = false
        var asked = false
        field = DictationInserter.Field(insertSelectedText: { _ in asked = true; return true })

        let outcome = inserter.insert("hello world")

        XCTAssertEqual(outcome, .copiedNeedsAccessibility)
        XCTAssertTrue(outcome.pillTitle.contains("Settings > Permissions"))
        XCTAssertFalse(asked)
        XCTAssertEqual(clipboard.string, "hello world")
        XCTAssertEqual(pastes, 0)
    }

    func testOutcomeLabels() {
        XCTAssertEqual(DictationOutcome.typed.pillTitle, "Typed")
        XCTAssertEqual(DictationOutcome.typed.notchLabel, "Typed")
        XCTAssertEqual(DictationOutcome.copiedNoTextField.notchLabel, "Copied")
    }

    // MARK: - Overlay

    func testDictationShowsDictatingThenTypedWithNoAgentStates() {
        let machine = StateMachine(storyboardDemoEnabled: false)
        machine.updateSTT(isRecording: true, partial: "hello", dictating: true)
        XCTAssertEqual(machine.state, .dictating)
        XCTAssertEqual(machine.state.particleTheme, .stt)
        XCTAssertEqual(
            NotchVisualLabelAllowlist.presentation(for: machine.state).labels, ["Dictating"]
        )
        machine.handleServiceEvent(source: "bridge", newState: "processing", text: nil)
        XCTAssertEqual(machine.state, .dictating, "an agent's processing never replaces a dictation")

        machine.updateSTT(isRecording: false, partial: "", dictating: false)
        XCTAssertEqual(machine.state, .idle, "no Sent and no Thinking after a dictation")
        machine.showDictationOutcome(.typed)
        XCTAssertEqual(machine.state, .dictated(.typed))
        XCTAssertNil(machine.state.particleTheme, "no particle field once typed")
        XCTAssertEqual(NotchVisualLabelAllowlist.presentation(for: machine.state).labels, ["Typed"])
        machine.dismissSent()
        XCTAssertEqual(machine.state, .idle)
    }

    // MARK: - Pill

    @MainActor
    func testDictationPillIsTheStandardListeningPillWithAPasteHint() throws {
        XCTAssertEqual(OverlayController.dictationHint(holdsToTalk: true), "Press Caps Lock to paste")
        XCTAssertEqual(OverlayController.dictationHint(holdsToTalk: false), "Release Control and Option to paste")
        for holds in [true, false] {
            XCTAssertEqual(
                OverlayController.listeningActionHint(for: .dictating, holdsToTalk: holds),
                OverlayController.dictationHint(holdsToTalk: holds)
            )
            XCTAssertEqual(
                OverlayController.listeningActionHint(for: .recording, holdsToTalk: holds),
                OverlayController.sendHint(holdsToTalk: holds)
            )
        }
        // Same entry title, same full title rule, same theme as the agent pill.
        XCTAssertEqual(
            OverlayController.compactPillTitle(for: .dictating, suffix: "..."),
            OverlayController.compactPillTitle(for: .recording, suffix: "...")
        )
        XCTAssertEqual(
            OverlayController.fullPillTitle(for: .dictating, actionHint: "Press Caps Lock to paste"),
            "Press Caps Lock to paste"
        )
        XCTAssertEqual(OverlayState.dictating.pillTheme, OverlayState.recording.pillTheme)

        // Rendered, the two pills have the same full layout: hint on top,
        // live words below, at the pill's full width.
        let agentRoot = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        let agent = TranscriptionPill(frame: .zero)
        agentRoot.addSubview(agent)
        agent.showFull(title: OverlayController.sendHint(holdsToTalk: false), body: "hello there",
                       theme: OverlayState.recording.pillTheme, animated: false)
        let dictationRoot = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        let dictation = TranscriptionPill(frame: .zero)
        dictationRoot.addSubview(dictation)
        dictation.showFull(title: OverlayController.dictationHint(holdsToTalk: true), body: "hello there",
                           theme: OverlayState.dictating.pillTheme, animated: false)
        XCTAssertEqual(dictation.frame.size, agent.frame.size)
        XCTAssertEqual(dictation.frame.width, 460)

        // No dictation tag or styling of its own.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let pillSource = try String(
            contentsOf: root.appendingPathComponent("Sources/relay-runner/Overlay/TranscriptionPill.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(pillSource.contains("dictationTag"))
        XCTAssertFalse(pillSource.contains("showDictation"))
    }
}
