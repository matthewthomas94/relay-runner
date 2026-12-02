import AppKit
import SwiftUI
import XCTest
@testable import relay_runner

@MainActor
final class SettingsInputControlsTests: XCTestCase {
    func testPickerMenuMatchesNarrowFieldAndResizes() throws {
        let window = host(HStack(spacing: 8) {
            SettingsMenuPicker("Voice", selection: .constant(0), options: [
                ("Puck (American Male)", 0), ("George (British Male)", 1),
                ("Isabella (British Female)", 2), ("Sky (American Female)", 3),
            ])
            SettingsActionButton(title: "Preview", icon: .play, prominence: .icon) {}
        }, size: NSSize(width: 280, height: 34))
        defer { window.close() }

        try click(NSPoint(x: 100, y: 17), in: window)
        let popup = try XCTUnwrap(window.childWindows?.first { $0.isVisible })
        XCTAssertFalse(popup.hasShadow, "the menu draws the kit shadow itself, without the system window outline")
        // The panel leaves room around the menu for that shadow.
        var menu = popup.frame.insetBy(dx: SettingsDropdownAnchorView.shadowInset, dy: SettingsDropdownAnchorView.shadowInset)
        XCTAssertEqual(menu.minX, window.frame.minX, accuracy: 0.5)
        XCTAssertEqual(menu.maxX, window.frame.maxX - (SharedActionButtonMetrics.controlHeight + 8), accuracy: 0.5)
        XCTAssertEqual(menu.height, 132, accuracy: 0.5)
        XCTAssertEqual(window.frame.minY - menu.maxY, 8, accuracy: 0.5)

        window.setContentSize(NSSize(width: 360, height: 34))
        window.contentView?.layoutSubtreeIfNeeded()
        settle()
        menu = popup.frame.insetBy(dx: SettingsDropdownAnchorView.shadowInset, dy: SettingsDropdownAnchorView.shadowInset)
        XCTAssertEqual(menu.minX, window.frame.minX, accuracy: 0.5)
        XCTAssertEqual(menu.maxX, window.frame.maxX - (SharedActionButtonMetrics.controlHeight + 8), accuracy: 0.5)
        XCTAssertEqual(menu.height, 132, accuracy: 0.5)
    }

    func testPickerOpensAndCommitsSelection() throws {
        var selection = 3
        let window = host(SettingsMenuPicker("Effort", selection: Binding(get: { selection }, set: { selection = $0 }),
                                             options: effortOptions), size: NSSize(width: 280, height: 34))
        defer { window.close() }
        let existingWindows = Set(NSApp.windows.map(\.windowNumber))
        try click(NSPoint(x: 140, y: 17), in: window)
        let popup = try XCTUnwrap(NSApp.windows.first { !existingWindows.contains($0.windowNumber) && $0.isVisible })
        defer { popup.orderOut(nil) }
        XCTAssertTrue(popup.styleMask.contains(.borderless))
        XCTAssertEqual(window.frame.minY - (popup.frame.maxY - SettingsDropdownAnchorView.shadowInset), 8, accuracy: 0.5)
        if let directory = ProcessInfo.processInfo.environment["RELAY_SETTINGS_RENDER_DIR"], let view = popup.contentView?.superview {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let url = URL(fileURLWithPath: directory).appendingPathComponent("settings-dropdown.png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
        try sendKey(125, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), to: popup)
        try sendKey(36, characters: "\r", to: popup)
        settle()
        XCTAssertEqual(selection, 4)
        XCTAssertFalse(popup.isVisible)
    }

    func testMenuKeyboardSelectionAndEscape() throws {
        var selection = 1
        var dismissals = 0
        let window = host(SettingsMenuOptions(
            title: "Effort", selection: Binding(get: { selection }, set: { selection = $0 }),
            options: [("Low", 0), ("Medium", 1), ("High", 2)],
            dismiss: { dismissals += 1 }
        ), size: NSSize(width: 280, height: 112))
        defer { window.close() }
        window.makeKey()
        settle()
        try sendKey(125, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), to: window)
        try sendKey(36, characters: "\r", to: window)
        XCTAssertEqual(selection, 2)
        XCTAssertEqual(dismissals, 1)
        try sendKey(53, characters: "\u{1b}", to: window)
        XCTAssertEqual(dismissals, 2)
        XCTAssertEqual(selection, 2, "Escape must not change the selected value")
    }

    func testPickerDismissesAndReopensWithoutChangingSelection() throws {
        var selection = 3
        let window = host(VStack(spacing: 0) {
            SettingsMenuPicker("Effort", selection: Binding(get: { selection }, set: { selection = $0 }),
                               options: effortOptions)
            Color.clear.frame(height: 66)
        }, size: NSSize(width: 280, height: 100))
        defer { window.close() }
        let field = NSPoint(x: 140, y: 83)

        try click(field, in: window)
        let firstPopup = try XCTUnwrap(window.childWindows?.first { $0.isVisible })
        try sendKey(53, characters: "\u{1b}", to: firstPopup)
        settle()
        XCTAssertFalse(firstPopup.isVisible)

        try click(field, in: window)
        let secondPopup = try XCTUnwrap(window.childWindows?.first { $0.isVisible })
        try click(NSPoint(x: 140, y: 10), in: window, throughApplication: true)
        settle()
        XCTAssertFalse(secondPopup.isVisible)

        try click(field, in: window)
        let thirdPopup = try XCTUnwrap(window.childWindows?.first { $0.isVisible })
        try click(field, in: window, throughApplication: true)
        settle()
        XCTAssertFalse(thirdPopup.isVisible)
        XCTAssertFalse(window.childWindows?.contains { $0.isVisible } ?? false, "Clicking the field must not reopen the menu")
        XCTAssertEqual(selection, 3)

        try click(field, in: window)
        let finalPopup = try XCTUnwrap(window.childWindows?.first { $0.isVisible })
        window.close()
        settle()
        settle()
        XCTAssertFalse(finalPopup.isVisible)
    }

    func testReopeningMidExitTurnsTheSameMenuAround() throws {
        let window = host(VStack(spacing: 0) {
            SettingsMenuPicker("Effort", selection: .constant(3), options: effortOptions)
            Color.clear.frame(height: 66)
        }, size: NSSize(width: 280, height: 100))
        defer { window.close() }
        let field = NSPoint(x: 140, y: 83)

        try click(field, in: window)
        let popup = try XCTUnwrap(window.childWindows?.first { $0.isVisible })
        // Close through the field, then reopen before the exit (0.16 s) ends.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: field, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        try click(field, in: window)
        settle()
        settle()
        settle()

        let visible = window.childWindows?.filter { $0.isVisible } ?? []
        XCTAssertEqual(visible.count, 1, "a reopened menu must not leave its exiting copy behind")
        XCTAssertTrue(visible.first === popup, "the exiting panel turns around instead of a second one appearing")
        XCTAssertEqual(popup.alphaValue, 1, accuracy: 0.01)
        XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(popup.contentView?.layer).transform))
    }

    func testMenuEasesOutWhenItsTriggerLeaves() throws {
        let model = DropdownTriggerModel()
        let window = host(DropdownTriggerFixture(model: model), size: NSSize(width: 280, height: 100))
        defer { window.close() }

        try click(NSPoint(x: 140, y: 83), in: window)
        let popup = try XCTUnwrap(window.childWindows?.first { $0.isVisible })
        // As the Terminal tab's Start button turns into End once an agent starts.
        model.showsTrigger = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        XCTAssertTrue(popup.isVisible, "the menu eases out instead of vanishing with its trigger")
        XCTAssertTrue(popup.ignoresMouseEvents)
        settle()
        settle()
        settle()
        XCTAssertFalse(popup.isVisible)
    }

    func testSwitchTogglesAndRespectsDisabledState() throws {
        var enabledValue = false
        var disabledValue = false
        let window = host(VStack(spacing: 0) {
            Toggle("Enabled option", isOn: Binding(get: { enabledValue }, set: { enabledValue = $0 }))
                .frame(width: 300, height: 40)
            Toggle("Disabled option", isOn: Binding(get: { disabledValue }, set: { disabledValue = $0 }))
                .disabled(true)
                .frame(width: 300, height: 40)
        }.toggleStyle(SettingsSwitchStyle()), size: NSSize(width: 300, height: 80))
        defer { window.close() }
        try click(NSPoint(x: 150, y: 60), in: window)
        XCTAssertTrue(enabledValue)
        try click(NSPoint(x: 150, y: 20), in: window)
        XCTAssertFalse(disabledValue)
    }

    func testSwitchKnobStaysInsideTrack() {
        let end = SettingsSwitchMetrics.inset + SettingsSwitchMetrics.knobTravel + SettingsSwitchMetrics.knobDiameter
        XCTAssertEqual(end + SettingsSwitchMetrics.inset, SettingsSwitchMetrics.trackSize.width)
    }

    func testStepperDisablesButtonsAtBounds() throws {
        var value = 1
        let window = host(SettingsStepper(
            title: "Budget", value: Binding(get: { value }, set: { value = $0 }), range: 1...2, unit: "MB"
        ), size: NSSize(width: 184, height: 34))
        defer { window.close() }
        try click(NSPoint(x: 14, y: 17), in: window)
        XCTAssertEqual(value, 1)
        try click(NSPoint(x: 170, y: 17), in: window)
        XCTAssertEqual(value, 2)
        try click(NSPoint(x: 170, y: 17), in: window)
        XCTAssertEqual(value, 2)
    }

    func testSliderSnapsPointerPositionsAndStepsInsideItsRange() {
        let range = 0.5...2.0
        XCTAssertEqual(SettingsSlider.value(atX: 196, width: 200, in: range, step: 0.1), 2.0)
        XCTAssertEqual(SettingsSlider.value(atX: 2, width: 200, in: range, step: 0.1), 0.5)
        XCTAssertEqual(SettingsSlider.value(atX: 150, width: 200, in: range, step: 0.1), 1.7, "Snaps to the nearest step")
        XCTAssertEqual(SettingsSlider.snapped(1.3 + 0.1, in: range, step: 0.1), 1.4, "No floating-point drift")
        XCTAssertEqual(SettingsSlider.snapped(2.05, in: range, step: 0.1), 2.0, "Stays inside the range")
        XCTAssertEqual(SettingsSlider.snapped(0.1 + 0.05 * 3, in: 0.1...1.0, step: 0.05), 0.25)
    }

    func testSliderHoldsADragAndArrowKeysUntilRelease() throws {
        // Pointer events cannot reach a gesture in an inactive test window, so this pins the
        // wiring to `SettingsDeferredEdit`, whose hold-until-release contract SettingsAutoSaveTests covers.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let contents = try String(contentsOf: root.appendingPathComponent(
            "Sources/relay-runner/Settings/SettingsInputControls.swift"), encoding: .utf8)
        let slider = try XCTUnwrap(contents.range(of: "struct SettingsSlider").map { String(contents[$0.lowerBound...]) })

        XCTAssertTrue(slider.contains("isDragging = false\n                    edit.flush()"), "Release writes the drag once")
        XCTAssertTrue(slider.contains("step: step), settlingAfter: nil)"), "A drag holds its value")
        XCTAssertTrue(slider.contains(".onKeyPress(keys: [.leftArrow, .rightArrow], phases: .up) { _ in edit.flush()"))
        XCTAssertTrue(slider.contains("edit.update(newValue, settlingAfter: delay) { value = $0 }"))
        XCTAssertFalse(slider.contains("        value = newValue\n"), "No write per drag step")
    }

    func testTextFieldSavesOnceAfterTypingPausesAndAtOnceWhenFocusLeaves() throws {
        var config = AppConfig()
        var saves = 0
        let autoSave = SettingsAutoSave(current: { config }, save: { config = $0; saves += 1; return nil })
        let window = host(SettingsTextField("Workspace folder", text: autoSave.binding(\.general.working_directory)),
                          size: NSSize(width: 300, height: 36))
        defer { window.close() }

        try click(NSPoint(x: 150, y: 18), in: window)
        try type("~/dev", in: window)
        XCTAssertEqual(saves, 0, "Typing does not save each character")
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(saves, 1, "One save, so one bridge reload, once typing pauses")
        XCTAssertEqual(config.general.working_directory, "~/dev")

        try type("/x", in: window)
        window.makeFirstResponder(nil)
        settle()
        XCTAssertEqual(saves, 2, "Leaving the field saves at once")
        XCTAssertEqual(config.general.working_directory, "~/dev/x")
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        XCTAssertEqual(saves, 2)
    }

    func testCompletedHotkeyCaptureSavesAtOnce() throws {
        var config = AppConfig()
        var saves = 0
        let autoSave = SettingsAutoSave(current: { config }, save: { config = $0; saves += 1; return nil })
        let window = host(KeyCaptureView(label: "Push-to-talk Key", showsLabel: false,
                                         value: autoSave.binding(\.stt.push_to_talk_key)),
                          size: NSSize(width: 300, height: 36))
        defer { window.close() }
        func captureField(in view: NSView) -> NSView? {
            if view.isAccessibilityElement(), view.accessibilityRole() == .button,
               view.accessibilityLabel() == "Push-to-talk Key" { return view }
            return view.subviews.lazy.compactMap(captureField).first
        }

        // Starts capture the way VoiceOver does; a click needs an active app.
        XCTAssertTrue(try XCTUnwrap(captureField(in: try XCTUnwrap(window.contentView))).accessibilityPerformPress())
        settle()
        XCTAssertEqual(saves, 0, "Starting a capture saves nothing")
        try sendKey(96, characters: String(UnicodeScalar(NSF5FunctionKey)!), to: window)
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(config.stt.push_to_talk_key, "F5")
    }

    func testRenderSettingsControls() throws {
        guard let directory = ProcessInfo.processInfo.environment["RELAY_SETTINGS_RENDER_DIR"] else {
            throw XCTSkip("Set RELAY_SETTINGS_RENDER_DIR to export the native control fixture")
        }
        let fixture = SettingsStack {
            SettingsSection("Activation") {
                SettingsControlRow("Activation Key") {
                    KeyCaptureView(label: "Activation Key", showsLabel: false, value: .constant("Caps Lock"))
                }
            }
            SettingsSection("Personal files") {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    SettingsActionButton(title: "Open local files", icon: .folder) {}
                    SettingsActionButton(title: "Refresh", icon: .refreshCw) {}
                }
                SettingsControlRow("Local cache budget", description: "Unsynced, pinned and active files are preserved.") {
                    SettingsStepper(title: "Local cache budget", value: .constant(256), range: 1...100_000, unit: "MB")
                }
                SettingsControlRow("Keep recently used files") {
                    SettingsStepper(title: "Keep recently used files", value: .constant(30), range: 0...3650, unit: "days")
                }
            }
            SettingsSection("Options") {
                SettingsControlRow("Enabled") { Toggle("Enabled", isOn: .constant(true)) }
                SettingsControlRow("Unchecked") { Toggle("Unchecked", isOn: .constant(false)) }
                SettingsControlRow("Unavailable") { Toggle("Unavailable", isOn: .constant(false)).disabled(true) }
            }
            SettingsSection("Playback") {
                SettingsControlRow("Playback Mode") {
                    SettingsSegmentedPicker("Playback Mode", selection: .constant(false), options: [
                        (label: "Auto-play", value: true),
                        (label: "Queue", value: false),
                    ])
                }
                SettingsControlRow("Speech Speed") {
                    SettingsSlider(value: .constant(1.3), in: 0.5...2.0, step: 0.1, label: { "\(String(format: "%.1f", $0))x" })
                }
                SettingsControlRow("Intensity") {
                    SettingsSlider(value: .constant(0.25), in: 0.1...1.0, step: 0.05, label: SessionWheelIntensity.percent).disabled(true)
                }
            }
            SettingsSection("Orchestrator Effort") {
                HStack(alignment: .top) {
                    SettingsMenuPicker("Effort", selection: .constant(3), options: effortOptions)
                    SettingsMenuOptions(title: "Effort", selection: .constant(3), options: effortOptions, dismiss: {})
                }
            }
        }
        .padding(24)
        .frame(width: 760)
        .background(GraphicalTheme.neutral1)
        .environment(\.colorScheme, .dark)
        let window = host(fixture, size: NSSize(width: 760, height: 900))
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let url = URL(fileURLWithPath: directory).appendingPathComponent("settings-controls.png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }

    private var effortOptions: [(label: String, value: Int)] {
        [("Low", 0), ("Medium", 1), ("High", 2), ("Extra High", 3), ("Max", 4)]
    }

    private func host<Content: View>(_ content: Content, size: NSSize) -> NSWindow {
        let window = ControlTestWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: size),
                                      styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content.transaction { $0.disablesAnimations = true })
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        settle()
        return window
    }

    private func click(_ point: NSPoint, in window: NSWindow, throughApplication: Bool = false) throws {
        if !throughApplication { window.makeKey() }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
            if throughApplication { NSApp.sendEvent(event) } else { window.sendEvent(event) }
        }
        settle()
    }

    private func sendKey(_ code: UInt16, characters: String, to window: NSWindow) throws {
        window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        )))
        settle()
    }

    /// Sends each character with no pause between keys, as fast typing does.
    private func type(_ text: String, in window: NSWindow) throws {
        for character in text.map(String.init) {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0
            )))
        }
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
}

@MainActor
private final class DropdownTriggerModel: ObservableObject {
    @Published var showsTrigger = true
}

private struct DropdownTriggerFixture: View {
    @ObservedObject var model: DropdownTriggerModel

    var body: some View {
        VStack(spacing: 0) {
            if model.showsTrigger {
                SettingsMenuPicker("Effort", selection: .constant(1), options: [("Low", 0), ("Medium", 1)])
            } else {
                Color.clear.frame(height: GraphicalTheme.controlHeight)
            }
            Color.clear.frame(height: 66)
        }
    }
}

private final class ControlTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}
