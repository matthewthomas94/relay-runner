import AppKit
import RelayRemoteProtocol
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-633: the chat's text box. How it grows, when Send is on, and tap to
/// talk: the words fill the box at the cursor, and nothing is ever sent.
final class AgentChatComposerTests: XCTestCase {
    // MARK: Growth

    func testTheBoxGrowsLineByLineToEightLinesThenScrolls() {
        let line = AgentChatComposerLayout.lineHeight
        XCTAssertGreaterThan(line, 15)
        XCTAssertEqual(AgentChatComposerLayout.textTopInset + line + AgentChatComposerLayout.textBottomInset, 36,
                       accuracy: 0.001, "One line is centred on the 36 pt buttons")
        XCTAssertEqual(AgentChatComposerLayout.boxHeight(lines: 1), 48, accuracy: 0.001)
        XCTAssertEqual(AgentChatComposerLayout.boxHeight(lines: 5), 48 + 4 * line, accuracy: 0.001)
        XCTAssertEqual(AgentChatComposerLayout.boxHeight(lines: 8), 48 + 7 * line, accuracy: 0.001)
        XCTAssertEqual(AgentChatComposerLayout.boxHeight(lines: 12), AgentChatComposerLayout.boxHeight(lines: 8))
        XCTAssertEqual(AgentChatComposerLayout.boxHeight(lines: 0), 48, "An empty box is one line tall")
        XCTAssertEqual(AgentChatComposerLayout.visibleLines(5), 5)
        XCTAssertEqual(AgentChatComposerLayout.visibleLines(12), 8)
        XCTAssertFalse(AgentChatComposerLayout.scrolls(1))
        XCTAssertFalse(AgentChatComposerLayout.scrolls(8))
        XCTAssertTrue(AgentChatComposerLayout.scrolls(12))
    }

    // MARK: Send

    func testSendIsOnOnlyWithTextOrAFileForAnAgentThatCanTakeIt() {
        func canSend(_ draft: String, files: Int = 0, canMessage: Bool = true) -> Bool {
            AgentChatComposerLayout.canSend(canMessage: canMessage, draft: draft, attachmentCount: files)
        }
        XCTAssertFalse(canSend(""))
        XCTAssertFalse(canSend("  \n "))
        XCTAssertTrue(canSend("Hello"))
        XCTAssertTrue(canSend("", files: 1))
        XCTAssertFalse(canSend("Hello", canMessage: false))
        XCTAssertFalse(canSend("", files: 2, canMessage: false))
    }

    func testTheMicSaysWhyItIsOff() {
        func reason(_ availability: AgentChatDictationAvailability, canMessage: Bool = true,
                    dictating: Bool = false) -> String? {
            AgentChatComposerLayout.micUnavailableReason(canMessage: canMessage, agentName: "Puck",
                                                         dictating: dictating, availability: availability)
        }
        XCTAssertNil(reason(.available))
        XCTAssertEqual(reason(.unavailable("Speech-to-text is still loading.")), "Speech-to-text is still loading.")
        XCTAssertEqual(reason(.available, canMessage: false), "Puck is not ready for a message.")
        XCTAssertNil(reason(.unavailable("Anything"), dictating: true), "A dictation can always be stopped")
    }

    func testTheDictationSourceNeedsMicrophoneAccessAndARunningEngine() {
        let denied = AppState.chatDictationSource(microphoneGranted: false, engine: nil)
        XCTAssertNil(denied.source)
        XCTAssertEqual(denied.reason?.contains("microphone access"), true)
        let stopped = AppState.chatDictationSource(microphoneGranted: true, engine: nil)
        XCTAssertNil(stopped.source)
        XCTAssertEqual(stopped.reason, "Speech-to-text is not running.")
    }

    // MARK: Dictation state machine

    func testDictationFillsTheBoxAtTheCursorAndKeepsTheRest() {
        var dictation = AgentChatDictation()
        let draft = "Fix the crash. Thanks"
        // The cursor after "crash." (UTF-16 offset 14).
        dictation.start(agent: .puck, draft: draft, selection: NSRange(location: 14, length: 0))
        XCTAssertEqual(dictation.phase, .listening)
        XCTAssertTrue(dictation.isListening(for: .puck))
        XCTAssertFalse(dictation.isListening(for: .george))

        XCTAssertNil(dictation.update(transcript: "", draft: draft), "No words yet: the box is left alone")
        let first = dictation.update(transcript: "It happens", draft: draft)
        XCTAssertEqual(first, "Fix the crash. It happens Thanks")
        let second = dictation.update(transcript: "It happens on launch.", draft: first!)
        XCTAssertEqual(second, "Fix the crash. It happens on launch. Thanks")
        XCTAssertNil(dictation.update(transcript: "It happens on launch.", draft: second!), "Same words, no change")
    }

    func testDictationIntoAnEmptyBoxAndReplacingASelection() {
        var empty = AgentChatDictation()
        empty.start(agent: .sky, draft: "", selection: nil)
        XCTAssertEqual(empty.update(transcript: "Hello there", draft: ""), "Hello there")

        var selection = AgentChatDictation()
        selection.start(agent: .sky, draft: "Open the old file", selection: NSRange(location: 9, length: 3))
        XCTAssertEqual(selection.update(transcript: "new", draft: "Open the old file"), "Open the new file")
    }

    func testTypingDuringDictationKeepsTheTypingAndAddsOnlyLaterWords() {
        var dictation = AgentChatDictation()
        dictation.start(agent: .puck, draft: "", selection: nil)
        let heard = dictation.update(transcript: "Check the build", draft: "")!
        let typed = heard + " please,"
        XCTAssertNil(dictation.update(transcript: "Check the build", draft: typed), "The typed text is kept as it is")
        XCTAssertEqual(dictation.update(transcript: "Check the build and the tests", draft: typed),
                       "Check the build please, and the tests")
    }

    func testStoppingWaitsForTheLastWordsThenEnds() {
        var dictation = AgentChatDictation()
        dictation.start(agent: .puck, draft: "", selection: nil)
        let partial = dictation.update(transcript: "Start all", draft: "")!
        dictation.stop()
        XCTAssertEqual(dictation.phase, .finishing)
        XCTAssertEqual(dictation.finish(transcript: "Start all four agents.", draft: partial), "Start all four agents.")
        XCTAssertEqual(dictation.phase, .idle)
        XCTAssertNil(dictation.agent)
        XCTAssertNil(dictation.update(transcript: "More words", draft: "Start all four agents."),
                     "An ended dictation adds nothing")
    }

    // MARK: Dictation through the chat model

    private final class Source: AgentChatDictationSource {
        var dictationUnavailableReason: String?
        var isDictating = false
        var dictationTranscript = ""
        var dictationLevel: Float = 0
        var begins = 0
        var ends = 0

        func beginDictation() -> Bool {
            guard dictationUnavailableReason == nil, !isDictating else { return false }
            begins += 1
            isDictating = true
            dictationTranscript = ""
            return true
        }

        func endDictation() { ends += 1 }
    }

    private final class RecordingLink: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        var sent: [Frame] = []
        func send(_ frame: Frame) -> Bool { sent.append(frame); return true }
        func connectIfNeeded() {}
        func close() {}
    }

    private func makeModel(_ source: Source?, link: RecordingLink = RecordingLink(), reason: String? = nil) -> AgentChatModel {
        let model = AgentChatModel(store: AgentChatStore(directory: nil),
                                   modeStore: WorkspaceTerminalModeStore(defaults: UserDefaults(suiteName: "agent-chat-composer")!),
                                   link: link)
        model.dictationSource = { (source, reason) }
        return model
    }

    func testTapToTalkStartsUpdatesAndStopsWithoutSendingAnything() {
        let source = Source()
        let link = RecordingLink()
        let model = makeModel(source, link: link)
        model.drafts[.puck] = "Note:"
        model.syncDictation()
        XCTAssertEqual(model.dictationAvailability, .available)

        model.toggleDictation(for: .puck, selection: nil)
        XCTAssertEqual(source.begins, 1)
        XCTAssertTrue(model.dictation.isListening(for: .puck))

        source.dictationTranscript = "keep my draft"
        source.dictationLevel = 0.6
        model.syncDictation()
        XCTAssertEqual(model.drafts[.puck], "Note: keep my draft")
        XCTAssertEqual(model.dictationLevel, 0.6, accuracy: 0.001)

        model.toggleDictation(for: .puck, selection: nil)
        XCTAssertEqual(source.ends, 1)
        XCTAssertEqual(model.dictation.phase, .finishing)
        // The engine's last pass refines the words, then it stops.
        source.dictationTranscript = "keep my draft when I switch agents."
        source.isDictating = false
        model.syncDictation()
        XCTAssertEqual(model.drafts[.puck], "Note: keep my draft when I switch agents.")
        XCTAssertEqual(model.dictation.phase, .idle)
        XCTAssertEqual(model.dictationLevel, 0)
        XCTAssertTrue(link.sent.isEmpty, "Dictation never sends a message or a command")
        XCTAssertTrue(model.messages(.puck).isEmpty)
    }

    func testTheMicIsOffWhileSpeechIsUnavailable() {
        let source = Source()
        source.dictationUnavailableReason = "Your iPhone is using the microphone."
        let model = makeModel(source)
        model.syncDictation()
        XCTAssertEqual(model.dictationAvailability, .unavailable("Your iPhone is using the microphone."))
        model.toggleDictation(for: .puck, selection: nil)
        XCTAssertEqual(source.begins, 0)
        XCTAssertFalse(model.dictation.isActive)

        let noPermission = makeModel(nil, reason: "Relay Runner needs microphone access.")
        noPermission.syncDictation()
        XCTAssertEqual(noPermission.dictationAvailability, .unavailable("Relay Runner needs microphone access."))
        noPermission.toggleDictation(for: .puck, selection: nil)
        XCTAssertFalse(noPermission.dictation.isActive)
    }

    func testTheEngineEndingTheDictationKeepsItsWords() {
        let source = Source()
        let model = makeModel(source)
        model.syncDictation()
        model.toggleDictation(for: .george, selection: nil)
        source.dictationTranscript = "Half a thought"
        model.syncDictation()
        // The session ended, or a phone took the microphone.
        source.isDictating = false
        model.syncDictation()
        XCTAssertEqual(model.drafts[.george], "Half a thought")
        XCTAssertFalse(model.dictation.isActive)
    }

    func testSendingWhileDictatingSendsTheBoxAndIgnoresLaterWords() throws {
        let source = Source()
        let link = RecordingLink()
        let model = makeModel(source, link: link)
        model.syncDictation()
        model.toggleDictation(for: .puck, selection: nil)
        source.dictationTranscript = "Ship it"
        model.syncDictation()
        XCTAssertTrue(model.send(to: .puck))
        XCTAssertEqual(source.ends, 1)
        XCTAssertFalse(model.dictation.isActive)
        XCTAssertEqual(link.sent.count, 1, "Only the user's own Send sends")
        source.dictationTranscript = "Ship it now"
        source.isDictating = false
        model.syncDictation()
        XCTAssertEqual(model.drafts[.puck], "")
    }

    // MARK: Undo

    func testCommandZUndoesAndShiftCommandZRedoesInTheTextBox() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        let host = NSHostingView(rootView: UndoProbeField())
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let field = try XCTUnwrap(Self.textField(in: host))
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("hello", replacementRange: editor.selectedRange())
        // The box keeps its own history, so the Edit menu's Undo (the
        // window's) never reaches it; the chat's key monitor does instead.
        XCTAssertFalse(editor.undoManager === window.undoManager)

        // Caps Lock (the Talk key) does not change the shortcut.
        XCTAssertTrue(AgentChatUndo.perform(Self.key("z", [.command, .capsLock]), in: editor))
        XCTAssertEqual(editor.string, "")
        XCTAssertTrue(AgentChatUndo.perform(Self.key("Z", [.command, .shift]), in: editor))
        XCTAssertEqual(editor.string, "hello")
        XCTAssertFalse(AgentChatUndo.perform(Self.key("z", [.command, .option]), in: editor))
        XCTAssertFalse(AgentChatUndo.perform(Self.key("x", .command), in: editor))
        XCTAssertEqual(editor.string, "hello")

        // Command-Delete deletes to the start of the line in the box.
        editor.insertText(" there", replacementRange: editor.selectedRange())
        let commandDelete = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{7F}",
            charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51
        )!
        XCTAssertFalse(window.performKeyEquivalent(with: commandDelete))
        editor.keyDown(with: commandDelete)
        XCTAssertEqual(editor.string, "")

        // Shift-arrows select in the box: by letter, with Option by word,
        // with Command to the start of the line.
        editor.insertText("one two three", replacementRange: editor.selectedRange())
        for (modifiers, selected) in [
            (NSEvent.ModifierFlags.shift, "e"),
            ([.shift, .option], "three"),
            ([.shift, .command], "one two three"),
        ] {
            editor.setSelectedRange(NSRange(location: 13, length: 0))
            let arrow = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers.union([.numericPad, .function]),
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{F702}",
                charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123
            )!
            XCTAssertFalse(window.performKeyEquivalent(with: arrow))
            editor.keyDown(with: arrow)
            XCTAssertEqual((editor.string as NSString).substring(with: editor.selectedRange()), selected)
        }
    }

    private static func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 6
        )!
    }

    private static func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField { return field }
        return view.subviews.lazy.compactMap { textField(in: $0) }.first
    }
}

/// The chat's text box as SwiftUI draws it.
private struct UndoProbeField: View {
    @State private var text = ""

    var body: some View {
        TextField("", text: $text, prompt: Text(""), axis: .vertical)
            .textFieldStyle(.plain)
    }
}
