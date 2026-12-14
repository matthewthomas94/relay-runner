import AppKit
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-640: the Talk and Dictate rows match Figma "Section / Activation":
/// 75 pt rows (11 pt padding), a 12 pt gap, and a 280 × 36 segmented control
/// whose bottom sits level with the two-line label block.
final class SettingsActivationRowsTests: XCTestCase {
    /// The Figma section is 625 pt wide: a 333 pt label column, 12 pt, 280 pt.
    private static let figmaWidth: CGFloat = 625
    private static let background = Color(red: 0.06, green: 0.07, blue: 0.09)

    func testActivationRowGeometryMatchesFigma() {
        XCTAssertEqual(ActivationRowLayout.headingSpacing, 8)
        XCTAssertEqual(ActivationRowLayout.verticalPadding, 11)
        XCTAssertEqual(ActivationRowLayout.labelControlSpacing, 12)
        XCTAssertEqual(ActivationRowLayout.controlWidth, 280)
        XCTAssertEqual(ActivationRowLayout.controlHeight, 36)
        XCTAssertEqual(
            Self.figmaWidth - ActivationRowLayout.controlWidth - ActivationRowLayout.labelControlSpacing, 333
        )
    }

    @MainActor
    func testTalkRowIsSeventyFivePointsTallWithTheControlBottomAligned() throws {
        let scale: CGFloat = 2
        let row = SettingsBottomAlignedControlRow(
            "Talk", description: AwarenessSettingsTab.talkDescription(holdsToTalk: false)
        ) {
            SettingsSegmentedPicker(
                "Talk", selection: .constant(SttConfig.ActivationMode.capsLock),
                options: AwarenessSettingsTab.activationOptions
            )
        }
        let renderer = ImageRenderer(content: row
            .frame(width: Self.figmaWidth)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
            .background(Self.background))
        renderer.scale = scale
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(CGFloat(image.width) / scale, Self.figmaWidth)
        XCTAssertEqual(CGFloat(image.height) / scale, 75, accuracy: 2)

        let bitmap = NSBitmapImageRep(cgImage: image)
        let reference = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        func inked(_ x: Int, _ y: Int) -> Bool {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
            return abs(color.redComponent - reference.redComponent)
                + abs(color.greenComponent - reference.greenComponent)
                + abs(color.blueComponent - reference.blueComponent) > 0.03
        }
        func inkRows(_ columns: Range<Int>) -> (top: CGFloat, bottom: CGFloat)? {
            let rows = (0..<bitmap.pixelsHigh).filter { y in columns.contains { inked($0, y) } }
            guard let top = rows.first, let bottom = rows.last else { return nil }
            return (CGFloat(top) / scale, CGFloat(bottom + 1) / scale)
        }
        let labelColumns = 0..<Int(333 * scale)
        let controlColumns = Int((Self.figmaWidth - ActivationRowLayout.controlWidth) * scale)..<bitmap.pixelsWide
        let label = try XCTUnwrap(inkRows(labelColumns))
        let control = try XCTUnwrap(inkRows(controlColumns))

        XCTAssertEqual(control.bottom - control.top, ActivationRowLayout.controlHeight, accuracy: 1.5)
        XCTAssertEqual(control.bottom, 75 - ActivationRowLayout.verticalPadding, accuracy: 2)
        // Level with the description's second line, not with the title.
        XCTAssertEqual(control.bottom, label.bottom, accuracy: 4)
        XCTAssertGreaterThan(control.top, label.top + 8)
    }

    /// Renders both Activation states for side-by-side comparison with Figma
    /// frames 01 and 02. Set RELAY_SETTINGS_RENDER_DIR to keep the PNGs.
    @MainActor
    func testRendersBothActivationStates() throws {
        for (name, mode) in [
            ("activation-talk-caps-lock", SttConfig.ActivationMode.capsLock),
            ("activation-talk-hold", SttConfig.ActivationMode.hold),
        ] {
            var stt = SttConfig()
            stt.input_mode = "caps_lock_toggle"
            AwarenessSettingsTab.setTalkMode(mode, in: &stt)
            let view = AwarenessSettingsTab(
                config: .constant(AwarenessConfig()), stt: .constant(stt), tts: .constant(TtsConfig())
            )
            let renderer = ImageRenderer(content: view
                .frame(width: Self.figmaWidth)
                .transaction { $0.animation = nil; $0.disablesAnimations = true }
                .background(Self.background))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, Int(Self.figmaWidth * 2))
            if let directory = ProcessInfo.processInfo.environment["RELAY_SETTINGS_RENDER_DIR"] {
                let url = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(to: url.appendingPathComponent("\(name).png"))
            }
        }
    }
}
