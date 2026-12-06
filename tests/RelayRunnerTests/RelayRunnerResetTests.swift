import AppKit
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-618: Settings › General's Reset Relay Runner.
final class RelayRunnerResetTests: XCTestCase {
    func testButtonOpensTheConfirmationWithTheAppKept() {
        var confirmation = RelayRunnerResetConfirmation(isPresented: false, removeApp: true)
        confirmation.request()
        XCTAssertEqual(confirmation, RelayRunnerResetConfirmation(isPresented: true, removeApp: false))
    }

    func testCancelClosesTheConfirmationAndDoesNothing() {
        var confirmation = RelayRunnerResetConfirmation()
        confirmation.request()
        confirmation.removeApp = true
        var performed: [Bool] = []
        let actions = GeneralSettingsTab.resetActions(
            confirmation: Binding(get: { confirmation }, set: { confirmation = $0 }),
            perform: { performed.append($0) }
        )

        XCTAssertEqual(actions.map(\.role), [.cancel, .destructive])
        actions[0].action()

        XCTAssertFalse(confirmation.isPresented)
        XCTAssertTrue(performed.isEmpty)
    }

    func testConfirmResetsWithTheRemoveAppChoice() {
        var confirmation = RelayRunnerResetConfirmation()
        confirmation.request()
        confirmation.removeApp = true
        var performed: [Bool] = []
        let actions = GeneralSettingsTab.resetActions(
            confirmation: Binding(get: { confirmation }, set: { confirmation = $0 }),
            perform: { performed.append($0) }
        )

        XCTAssertEqual(actions[1].title, RelayRunnerReset.confirmTitle)
        actions[1].action()

        XCTAssertEqual(performed, [true])
        XCTAssertFalse(confirmation.isPresented)
    }

    func testSheetSaysTheSignInsAreKeptAndWhenAnAdministratorIsNeeded() {
        XCTAssertTrue(RelayRunnerReset.kept.contains { $0.contains("Claude and Codex sign-ins") })
        XCTAssertTrue(RelayRunnerReset.removeAppNote(needsAdministrator: true).contains("administrator password"))
        XCTAssertFalse(RelayRunnerReset.removeAppNote(needsAdministrator: false).contains("asks for"))
        XCTAssertFalse(RelayRunnerReset.needsAdministrator(
            toRemove: FileManager.default.temporaryDirectory.appendingPathComponent("Relay Runner.app")
        ))
    }

    /// The reset refuses to run beside a process whose command line names
    /// relay-runner, so the job's own must not.
    func testResetJobCopiesRelayRSOutOfTheBundleUnderANeutralName() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Relay Runner.app")
        let macOS = bundle.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let relayRS = macOS.appendingPathComponent("relay-rs")
        try Data("#!/bin/sh\n".utf8).write(to: relayRS)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: relayRS.path)

        let job = try RelayRunnerReset.Job.prepare(bundle: bundle, temporary: root)

        XCTAssertTrue(FileManager.default.isExecutableFile(
            atPath: job.directory.appendingPathComponent("relay-rs").path
        ))
        XCTAssertFalse(job.directory.path.contains("relay-runner"))
        XCTAssertFalse(job.log.path.contains("relay-runner"))
        let script = try String(contentsOf: job.script, encoding: .utf8)
        XCTAssertTrue(script.contains(
            "fresh-install --reset-profile all --execute \\\n    --confirm-daemon-stopped --confirm-profile all"
        ))
        XCTAssertFalse(script.contains("relay-runner"))
        XCTAssertThrowsError(try RelayRunnerReset.Job.prepare(bundle: root.appendingPathComponent("Missing.app"), temporary: root))
    }

    /// Evidence renders of the Reset section and the confirmation, written
    /// only when RR_RENDER_DIR names a folder.
    @MainActor
    func testRenderResetSectionAndConfirmation() throws {
        guard let folder = ProcessInfo.processInfo.environment["RR_RENDER_DIR"] else {
            throw XCTSkip("Set RR_RENDER_DIR to render the Reset section and its confirmation.")
        }
        let section = SettingsSection("Reset") {
            SettingsRow {
                SettingsRowLabel(RelayRunnerReset.title, description: RelayRunnerReset.rowDescription)
                Spacer()
                SettingsActionButton(title: RelayRunnerReset.buttonTitle, icon: .rotateCcw, prominence: .danger) {}
            }
        }
        .padding(24)
        .frame(width: 640)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        let sheet = GraphicalDialogView(
            title: "\(RelayRunnerReset.title)?",
            message: RelayRunnerReset.sheetMessage,
            accessory: AnyView(RelayRunnerResetSheetContent(removeApp: .constant(false), needsAdministrator: true)),
            actions: GeneralSettingsTab.resetActions(confirmation: .constant(RelayRunnerResetConfirmation()), perform: { _ in }),
            dismiss: {}
        )
        .frame(width: 640, height: 640)
        .background(Color(white: 0.12))
        try render(section, to: URL(fileURLWithPath: folder).appendingPathComponent("rr-618-reset-section.png"))
        try render(sheet, to: URL(fileURLWithPath: folder).appendingPathComponent("rr-618-reset-confirmation.png"))
    }

    @MainActor
    private func render(_ view: some View, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let data = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?
            .representation(using: .png, properties: [:]))
        try data.write(to: url)
    }
}
