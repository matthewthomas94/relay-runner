import XCTest
@testable import relay_runner

final class LucideIconTests: XCTestCase {
    func testEveryIconDrawsInsideRunesViewBox() {
        let viewBox = CGRect(x: 0, y: 0, width: 24, height: 24)
        for icon in LucideIcon.allCases {
            let stroke = icon.geometry.stroke
            XCTAssertFalse(stroke.isEmpty, "\(icon.rawValue)")
            XCTAssertTrue(viewBox.contains(stroke.boundingRect), "\(icon.rawValue) leaves the 24-unit box")
        }
    }

    /// Rune paints a dot such as the one in tag as a filled path beside a
    /// stroked copy, so a filled element must not be stroked a second time.
    func testAFilledElementIsFilledAndNotStroked() throws {
        let geometry = try LucideGeometry(elements: [
            .filled(.circle(cx: 7, cy: 7, r: 1)),
            .line(x1: 12, y1: 12, x2: 20, y2: 12),
        ])
        XCTAssertEqual(geometry.fill.boundingRect, CGRect(x: 6, y: 6, width: 2, height: 2))
        XCTAssertEqual(geometry.stroke.boundingRect, CGRect(x: 12, y: 12, width: 8, height: 0))
    }

    /// Both apps' icon data comes from the pinned Rune Icons commit, and the
    /// names the app stores for project icons keep their meaning.
    func testTheGeneratedIconsComeFromThePinnedRuneCommit() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for path in ["Sources/relay-runner/Board/LucideIcons.generated.swift",
                     "ios/RelayRemote/DesignSystem/Lucide/LucideIcons.generated.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            XCTAssertTrue(source.contains("Rune Icons (commit 0da26cdcd73929f4d0749050d38f11f6b8c682ca)"), path)
            XCTAssertFalse(source.contains("lucide-icons/lucide"), path)
        }
        XCTAssertEqual(LucideIcon(rawValue: "layers"), .layers)
        XCTAssertEqual(ProjectIconStore.defaultIcon, .layers)
    }

    /// Strokes are 1.5 points at every size, not 1.5 units of the 24-unit box.
    func testIconsStrokeAtOneAndAHalfPoints() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/relay-runner/Board/LucideIcon.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(source.contains("strokeWidth: CGFloat = 1.5"))
        XCTAssertTrue(source.contains("StrokeStyle(lineWidth: strokeWidth,"))
    }

    /// The app draws its bundled Rune icons, so SF Symbols must not creep back in.
    func testTheAppDrawsBundledIconsInsteadOfSFSymbols() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/relay-runner")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let contents = try String(contentsOf: file, encoding: .utf8)
            for marker in ["Image(systemName:", "systemSymbolName:", "systemImage:"] where contents.contains(marker) {
                offenders.append("\(file.lastPathComponent): \(marker)")
            }
        }
        XCTAssertEqual(offenders, [])
    }
}
