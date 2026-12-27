import RelayRemoteKit
import SwiftUI
import UIKit
import XCTest
@testable import RelayRemote

/// RR-671: the Notetaker dock as VoiceOver reads and presses it, in the app's
/// own tab view, recording from a synthetic microphone with no Mac.
@MainActor
final class NotetakerDockInteractionTests: XCTestCase {
    private var window: UIWindow!
    private var model: AppModel!
    private var directory: URL!

    override func setUp() async throws {
        // SwiftUI builds its accessibility elements only while something reads them.
        let library = try XCTUnwrap(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let symbol = try XCTUnwrap(dlsym(library, "_AXSApplicationAccessibilitySetEnabled"))
        unsafeBitCast(symbol, to: (@convention(c) (Bool) -> Void).self)(true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("NotetakerDockTests-\(UUID().uuidString)")
        model = AppModel(recordingStore: RecordingStore(directory: directory), noteMicrophone: SyntheticMicrophone())
        window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        window.rootViewController = UIHostingController(rootView: MainTabView(model: model, initialTab: .notetaker))
        window.isHidden = false
    }

    override func tearDown() async throws {
        await model.recorder.cancel().value
        window.isHidden = true
        window = nil
        model = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func elements(_ root: NSObject) -> [NSObject] {
        if root.accessibilityElementsHidden { return [] }
        if root.isAccessibilityElement { return [root] }
        let children = (root.accessibilityElements as? [NSObject]) ?? (root as? UIView)?.subviews ?? []
        return children.flatMap(elements)
    }

    private var labels: [String] { elements(window).compactMap(\.accessibilityLabel) }

    private func element(_ label: String, timeout: Double = 5, line: UInt = #line) async throws -> NSObject {
        for _ in 0..<Int(timeout / 0.05) {
            if let found = elements(window).first(where: { $0.accessibilityLabel == label }) { return found }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("no “\(label)” in \(labels)", line: line)
        throw CancellationError()
    }

    private func press(_ label: String, line: UInt = #line) async throws {
        let found = try await element(label, line: line)
        XCTAssertTrue(found.accessibilityActivate(), label, line: line)
    }

    private func wait(_ message: String, line: UInt = #line, until condition: () -> Bool) async throws {
        for _ in 0..<120 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "\(message): \(labels)", line: line)
    }

    private var files: [String] { (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] }

    func testEveryButtonIsNamedAndASavedRecordingIsACardAtOnce() async throws {
        try await press("Start Notetaker")
        for label in ["Recording", "Cancel", "Pause", "Save"] { _ = try await element(label) }
        XCTAssertFalse(labels.contains("Start Notetaker"))
        _ = try await element("1 second")
        try await press("Pause")
        for label in ["Paused", "Resume"] { _ = try await element(label) }
        try await press("Resume")
        _ = try await element("Pause")
        try await press("Save")
        _ = try await element("Start Notetaker")
        try await wait("the recording waits for the Mac at the top") {
            labels.contains { $0.contains("Waiting for your Mac") } && labels.contains("This week  1")
        }
        XCTAssertEqual(files.count, 1)
    }

    func testCancelAsksFirst() async throws {
        try await press("Start Notetaker")
        try await press("Cancel")
        _ = try await element("Confirm cancel")
        XCTAssertEqual(model.recorder.phase, .recording, "one tap discards nothing")
        _ = try await element("Cancel", timeout: 6)
        XCTAssertEqual(model.recorder.phase, .recording)
        XCTAssertEqual(files.count, 1)
        try await press("Cancel")
        try await press("Confirm cancel")
        _ = try await element("Start Notetaker")
        XCTAssertEqual(files, [])
    }
}
