import RelayRemoteKit
import SwiftUI
import UIKit
import XCTest
@testable import RelayRemote

/// RR-670: the tab bar, the notes and an open note as VoiceOver reads and
/// presses them, in the app's own tab view on sample notes.
@MainActor
final class NoteSheetInteractionTests: XCTestCase {
    private var window: UIWindow!
    private var model: AppModel!

    override func setUp() async throws {
        // SwiftUI builds its accessibility elements only while something reads them.
        let library = try XCTUnwrap(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let symbol = try XCTUnwrap(dlsym(library, "_AXSApplicationAccessibilitySetEnabled"))
        unsafeBitCast(symbol, to: (@convention(c) (Bool) -> Void).self)(true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        model = AppModel()
        window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
    }

    /// Once per test: a second screen's sample would replace the first's.
    private func show(note: String? = nil) {
        window.rootViewController = UIHostingController(rootView: MainTabView(
            model: model, initialTab: .notetaker, notesSample: NotesSample.debugSample(list: "list", note: note)))
        window.isHidden = false
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
        model = nil
    }

    private func elements(_ root: NSObject) -> [NSObject] {
        if root.accessibilityElementsHidden { return [] }
        if root.isAccessibilityElement { return [root] }
        let children = (root.accessibilityElements as? [NSObject]) ?? (root as? UIView)?.subviews ?? []
        return children.flatMap(elements)
    }

    private var labels: [String] { elements(window).compactMap(\.accessibilityLabel) }

    private func element(_ prefix: String, timeout: Double = 5, line: UInt = #line) async throws -> NSObject {
        for _ in 0..<Int(timeout / 0.05) {
            if let found = elements(window).first(where: { $0.accessibilityLabel?.hasPrefix(prefix) == true }) { return found }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("no “\(prefix)” in \(labels)", line: line)
        throw CancellationError()
    }

    private func press(_ prefix: String, line: UInt = #line) async throws {
        let found = try await element(prefix, line: line)
        XCTAssertTrue(found.accessibilityActivate(), prefix, line: line)
    }

    private func wait(_ message: String, line: UInt = #line, until condition: () -> Bool) async throws {
        for _ in 0..<120 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "\(message): \(labels)", line: line)
    }

    func testDeleteAsksFirstThenClosesTheSheetAndRemovesTheCard() async throws {
        show()
        for tab in ["Agents", "Workspace", "Notetaker", "Settings"] { _ = try await element(tab) }
        _ = try await element("This week")
        try await press("N19")
        for name in ["Close", "Copy note", "Copy transcript", "Delete", "Ask about this note", "Send"] {
            _ = try await element(name)
        }
        XCTAssertFalse(labels.contains("Settings"), "what is behind the note is out of reach")

        try await press("Delete")
        _ = try await element("Confirm delete")
        XCTAssertTrue(model.notes.deleting.isEmpty, "one tap deletes nothing")
        // Four seconds later it is a bin again, and has still deleted nothing.
        _ = try await element("Delete", timeout: 6)
        XCTAssertTrue(model.notes.isOpen)
        XCTAssertTrue(model.notes.deleted.isEmpty)

        try await press("Delete")
        try await press("Confirm delete")
        try await wait("the sheet closes") { !model.notes.isOpen }
        try await wait("the card goes") { !labels.contains { $0.hasPrefix("N19") } }
        _ = try await element("N18")
    }

    /// The sample's first question fails.
    func testAFailedQuestionStaysWithRetryAndIsThenAnswered() async throws {
        show(note: "failing")
        _ = try await element("Ask about this note")
        let note = try XCTUnwrap(model.notes.shown)
        model.notes.setSample(.init(draft: "Who is it for?"))
        try await wait("Send is lit") {
            elements(window).contains { $0.accessibilityLabel == "Send" && !$0.accessibilityTraits.contains(.notEnabled) }
        }
        try await press("Send")
        _ = try await element("Who is it for?")
        _ = try await element("Notetaker is reading this note")
        try await press("Retry")
        _ = try await element("Who is it for?")
        _ = try await element("That is question 1 about this note")
        XCTAssertFalse(labels.contains("Retry"))
        XCTAssertEqual(model.notes.conversation(note.id).messages.count, 2)
    }

    func testEveryTabIsReachedByATap() async throws {
        show()
        for (tab, shows) in [("Settings", "Settings"), ("Notetaker", "This week"), ("Agents", "Agents"), ("Notetaker", "This week")] {
            try await press(tab)
            try await wait("\(tab) is selected") {
                elements(window).contains { $0.accessibilityLabel == tab && $0.accessibilityTraits.contains(.selected) }
            }
            _ = try await element(shows)
        }
    }
}
