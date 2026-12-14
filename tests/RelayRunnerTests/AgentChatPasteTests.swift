import AppKit
import XCTest
@testable import relay_runner

final class AgentChatPasteTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var directory: URL!

    override func setUp() {
        pasteboard = NSPasteboard(name: NSPasteboard.Name("AgentChatPasteTests-\(UUID().uuidString)"))
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: directory)
    }

    func testACopiedImageIsSavedAsAPNGAndAttached() throws {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 4).fill()
        image.unlockFocus()
        pasteboard.clearContents()
        pasteboard.writeObjects([image])

        let urls = try XCTUnwrap(AgentChatPaste.attachments(from: pasteboard, imageDirectory: directory))
        XCTAssertEqual(urls.count, 1)
        XCTAssertEqual(urls[0].pathExtension, "png")
        XCTAssertTrue(urls[0].path.hasPrefix(directory.path))
        XCTAssertNotNil(NSImage(contentsOf: urls[0]))

        // Sent, it previews at the file's own proportions.
        let preview = try XCTUnwrap(AgentChatMedia.sentImage(urls[0]))
        XCTAssertEqual(preview.kind, .image)
        XCTAssertEqual(preview.path, urls[0].path)
        XCTAssertNotNil(preview.width)
        XCTAssertEqual(preview.aspectRatio, 1)
    }

    func testCopiedFilesAttachAsTheyAre() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString).txt")
        try "hi".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])

        XCTAssertEqual(AgentChatPaste.attachments(from: pasteboard, imageDirectory: directory)?.map(\.standardizedFileURL),
                       [file.standardizedFileURL])
    }

    func testPlainTextPastesIntoTheTextBox() {
        pasteboard.clearContents()
        pasteboard.setString("hello", forType: .string)
        XCTAssertNil(AgentChatPaste.attachments(from: pasteboard, imageDirectory: directory))
    }

    func testOnlyCommandVCountsAsPaste() throws {
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: 0, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 9))
        }
        XCTAssertTrue(AgentChatPaste.isPaste(try key("v", .command)))
        XCTAssertFalse(AgentChatPaste.isPaste(try key("v", [.command, .shift])))
        XCTAssertFalse(AgentChatPaste.isPaste(try key("v", [])))
    }
}
