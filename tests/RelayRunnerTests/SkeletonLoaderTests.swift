import AppKit
import XCTest
@testable import relay_runner

final class SkeletonLoaderTests: XCTestCase {
    private let boardTop = BoardSurfaceLayout.columnTopPadding - 34

    func testBoardSkeletonSketchesTheOverviewAndEachLane() {
        let bounds = CGRect(x: 0, y: 0, width: 1_400, height: 760)
        let panels = SkeletonLoaderView.panels(for: .board(columnTop: boardTop), in: bounds)
        XCTAssertEqual(panels.count, ProgramBoardLane.allCases.count + 1)
        XCTAssertEqual(panels.first?.minX, BoardSurfaceLayout.horizontalPadding)
        XCTAssertEqual(panels.last?.maxX ?? 0, bounds.width - BoardSurfaceLayout.horizontalPadding, accuracy: 0.001)
        XCTAssertEqual(panels[1].minX - panels[0].maxX, BoardSurfaceLayout.columnSpacing, accuracy: 0.001)
        for panel in panels {
            XCTAssertEqual(panel.minY, boardTop)
            XCTAssertLessThanOrEqual(panel.height, BoardSurfaceLayout.columnHeight)
            XCTAssertLessThanOrEqual(panel.maxY, bounds.maxY - ProgramBoardBackdropStyle.bottomPadding)
        }

        let bones = SkeletonLoaderView.bones(for: .board(columnTop: boardTop), in: bounds)
        let control = SharedActionButtonMetrics.controlHeight
        for panel in panels {
            let header = bones.filter { $0.style == .outline && panel.contains($0.rect) && $0.rect.minY < panel.minY + 60 }
            XCTAssertEqual(header.count, 1, "Every column header has its action")
            XCTAssertEqual(header.first?.rect.height, control)
            XCTAssertEqual(header.first?.rect.maxX ?? 0, panel.maxX - ProgramBoardLayout.headerLeadingInset, accuracy: 0.001)
        }
        for lane in panels.dropFirst() {
            let cards = bones.filter { $0.style == .outline && lane.contains($0.rect) && $0.rect.height > control }
            XCTAssertFalse(cards.isEmpty, "Every lane shows ticket cards")
            XCTAssertEqual(cards.first?.rect.minY, lane.minY + ProgramBoardLayout.workCardTopOffset)
        }
        // RR-604: Projects lists rows, each with its Finder button, not cards.
        let projects = panels[0]
        let finderButtons = bones.filter {
            $0.style == .outline && projects.contains($0.rect) && $0.rect.minY > projects.minY + 60
        }
        XCTAssertEqual(finderButtons.count, 3, "Three project rows")
        XCTAssertTrue(finderButtons.allSatisfy { $0.rect.size == CGSize(width: control, height: control) })
        XCTAssertEqual(finderButtons.first?.rect.midY ?? 0,
                       projects.minY + ProgramBoardLayout.projectListTopOffset + ProgramBoardLayout.projectRowHeight / 2,
                       accuracy: 0.001)
    }

    func testTerminalSkeletonSketchesAWelcomeOutputAndPrompt() throws {
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 667)
        let bones = SkeletonLoaderView.bones(for: .terminal, in: bounds)
        XCTAssertTrue(SkeletonLoaderView.panels(for: .terminal, in: bounds).isEmpty)
        let outlines = bones.filter { $0.style == .outline }
        XCTAssertEqual(outlines.count, 2, "A welcome box and a prompt box")
        let welcome = try XCTUnwrap(outlines.min { $0.rect.minY < $1.rect.minY })
        let prompt = try XCTUnwrap(outlines.max { $0.rect.minY < $1.rect.minY })
        XCTAssertEqual(welcome.rect.minY, 20)
        XCTAssertGreaterThan(prompt.rect.minY, bounds.midY, "The prompt sits at the bottom")
        XCTAssertEqual(prompt.rect.width, bounds.width - 40)
        let output = bones.filter { $0.style == .fill && $0.rect.minY > welcome.rect.maxY && $0.rect.maxY < prompt.rect.minY }
        XCTAssertFalse(output.isEmpty, "Lines of output sit between them")
        for bone in bones {
            XCTAssertTrue(bounds.contains(bone.rect))
        }
    }

    func testNotesSkeletonSketchesTheListAndTheLibraryChat() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1_400, height: 760)
        let panels = SkeletonLoaderView.panels(for: .notes, in: bounds)
        XCTAssertEqual(panels.count, 2, "The list panel and the chat's panel")
        XCTAssertEqual(panels[0].width, BoardSurfaceLayout.boardColumnWidth(rowWidth: bounds.width), accuracy: 0.001)
        XCTAssertEqual(panels[1].minX - panels[0].maxX, BoardSurfaceLayout.columnSpacing, accuracy: 0.001)
        XCTAssertEqual(panels[1].maxX, bounds.maxX)
        let bones = SkeletonLoaderView.bones(for: .notes, in: bounds)
        try assertListAndChat(bones, panels: panels, headerHeight: SkeletonLoaderView.notesHeaderHeight, bounds: bounds)
        let start = try XCTUnwrap(bones.first { $0.style == .outline && $0.rect.maxY <= SkeletonLoaderView.notesHeaderHeight })
        XCTAssertEqual(start.rect.maxX, panels[1].maxX - 22, accuracy: 0.001, "Start Notetaker sits at the header's right")
    }

    /// A title, a search field and its button over cards in the list panel;
    /// a centred hint over a composer and its button in the chat panel.
    private func assertListAndChat(_ bones: [SkeletonBone], panels: [CGRect], headerHeight: CGFloat, bounds: CGRect) throws {
        let list = panels[0]
        let chat = panels[1]
        let listOutlines = bones.filter { $0.style == .outline && list.contains($0.rect) }
        XCTAssertGreaterThan(listOutlines.count, 4, "A search field, its button and several cards")
        for outline in listOutlines {
            XCTAssertGreaterThan(outline.rect.minY, headerHeight, "The list sits under its header")
        }
        let search = try XCTUnwrap(listOutlines.min { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) })
        XCTAssertEqual(search.rect.minY, headerHeight + 18)
        XCTAssertEqual(search.rect.height, ProgramTicketPanelStyle.compactFieldHeight)
        let title = try XCTUnwrap(bones.first { $0.style == .fill && $0.rect.maxY < headerHeight && list.contains($0.rect) })
        XCTAssertEqual(title.rect.minX, list.minX + 22)

        let composer = bones.filter { $0.style == .outline && chat.contains($0.rect) && $0.rect.minY > headerHeight }
        XCTAssertEqual(composer.count, 2, "The composer and its send button")
        for outline in composer {
            XCTAssertEqual(outline.rect.maxY, chat.maxY - 20, accuracy: 0.001, "The composer sits at the bottom")
        }
        let hint = bones.filter { $0.style == .fill && chat.contains($0.rect) }
        XCTAssertEqual(hint.count, 2, "A hint's title and its supporting line")
        for line in hint {
            XCTAssertEqual(line.rect.midX, chat.midX, accuracy: 0.001)
        }
        for bone in bones {
            XCTAssertTrue(panels.contains { $0.contains(bone.rect) }, "\(bone.rect)")
        }
    }

    func testChatSkeletonSketchesTheHintAndComposer() throws {
        let bounds = CGRect(x: 0, y: 0, width: 700, height: 420)
        XCTAssertEqual(SkeletonLoaderView.panels(for: .chat, in: bounds), [], "The chat sits in its pane's panel")
        let bones = SkeletonLoaderView.bones(for: .chat, in: bounds)
        let outlines = bones.filter { $0.style == .outline }
        XCTAssertEqual(outlines.count, 2, "The composer and its send button")
        XCTAssertEqual(outlines.map(\.rect.maxY), [bounds.maxY, bounds.maxY])
        XCTAssertEqual(outlines.map(\.rect.maxX).max(), bounds.maxX)
        XCTAssertEqual(bones.filter { $0.style == .fill }.count, 2, "The hint's title and supporting line")
        for bone in bones {
            XCTAssertTrue(bounds.contains(bone.rect), "\(bone.rect)")
        }
    }

    /// An agent's chat while its session starts: whole bubbles in the chat's
    /// column, the newest at the bottom, the user's turns on the right.
    func testAgentChatSkeletonSketchesAConversation() throws {
        for size in [CGSize(width: 380, height: 500), CGSize(width: 900, height: 520), CGSize(width: 1_800, height: 900)] {
            let bounds = CGRect(origin: .zero, size: size)
            XCTAssertEqual(SkeletonLoaderView.panels(for: .agentChat, in: bounds), [], "The chat sits in the agent's panel")
            let bones = SkeletonLoaderView.bones(for: .agentChat, in: bounds)
            let bubbles = bones.filter { $0.style == .outline }.map(\.rect)
            let width = min(size.width, AgentChatLayout.columnMaxWidth)
            let column = CGRect(x: bounds.midX - width / 2, y: 0, width: width, height: size.height)
            XCTAssertGreaterThan(bubbles.count, 2, "\(size)")
            XCTAssertEqual(try XCTUnwrap(bubbles.first).maxY, bounds.maxY, "The newest bubble sits at the bottom")
            for (index, bubble) in bubbles.enumerated() {
                XCTAssertTrue(column.contains(bubble), "\(bubble)")
                if index.isMultiple(of: 2) {
                    XCTAssertEqual(bubble.minX, column.minX, accuracy: 0.001, "Replies are on the left")
                } else {
                    XCTAssertEqual(bubble.maxX, column.maxX, accuracy: 0.001, "The user's turns are on the right")
                }
            }
            for line in bones where line.style == .fill {
                XCTAssertTrue(bubbles.contains { $0.contains(line.rect) }, "\(line.rect)")
            }
        }
    }

    func testSettingsSkeletonSketchesTheCategoriesSettingsAndAgentCards() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1_400, height: 760)
        let panels = SkeletonLoaderView.panels(for: .settings, in: bounds)
        XCTAssertEqual(panels.count, 2 + SessionAgent.allCases.count, "Categories, settings and one card per agent")
        let sidebar = panels[0]
        let pane = panels[1]
        let gridWidth = SettingsAgentCardLayout.width(availableWidth: bounds.width)
        XCTAssertEqual(sidebar.width, BoardSurfaceLayout.boardColumnWidth(rowWidth: bounds.width), accuracy: 0.001)
        XCTAssertEqual(pane.minX - sidebar.maxX, BoardSurfaceLayout.columnSpacing, accuracy: 0.001)
        XCTAssertEqual(pane.maxX, bounds.maxX - gridWidth - BoardSurfaceLayout.columnSpacing, accuracy: 0.001)
        let cards = Array(panels.dropFirst(2))
        let expected = SettingsAgentCardLayout.gridFrames(
            in: CGSize(width: gridWidth, height: bounds.height), spacing: BoardSurfaceLayout.columnSpacing
        ).map { $0.offsetBy(dx: bounds.maxX - gridWidth, dy: 0) }
        XCTAssertEqual(cards, expected)

        let bones = SkeletonLoaderView.bones(for: .settings, in: bounds)
        let categoryIcons = bones.filter { sidebar.contains($0.rect) && $0.rect.size == CGSize(width: 16, height: 16) }
        XCTAssertEqual(categoryIcons.count, SettingsCategory.allCases.count, "One row per category")
        XCTAssertEqual(categoryIcons.first.map { $0.rect.midY - 24 }, ProgramBoardLayout.projectListTopOffset,
                       "Rows start where the board's project rows do")
        let controls = bones.filter { $0.style == .outline && pane.contains($0.rect) }
        XCTAssertGreaterThan(controls.count, 3, "Settings rows with their controls")
        for control in controls {
            XCTAssertEqual(control.rect.height, SharedActionButtonMetrics.controlHeight)
            XCTAssertEqual(control.rect.maxX, pane.maxX - SettingsContentStyle.workspace.detailPadding.trailing, accuracy: 0.001,
                           "Controls keep to the right of their rows")
        }
        for card in cards {
            XCTAssertEqual(bones.filter { $0.style == .outline && card.contains($0.rect) }.count, 1, "The Work style picker")
            XCTAssertGreaterThanOrEqual(bones.filter { $0.style == .fill && card.contains($0.rect) }.count, 1, "The name")
        }
        for bone in bones {
            XCTAssertTrue(panels.contains { $0.contains(bone.rect) }, "\(bone.rect)")
        }
    }

    func testSkeletonsShowNoText() {
        for (layout, size) in [
            (SkeletonLoaderLayout.board(columnTop: boardTop), CGSize(width: 1_400, height: 760)),
            (.terminal, CGSize(width: 900, height: 420)),
            (.notes, CGSize(width: 1_400, height: 760)),
            (.settings, CGSize(width: 1_400, height: 760)),
            (.chat, CGSize(width: 700, height: 420)),
            (.agentChat, CGSize(width: 900, height: 520)),
        ] {
            let view = SkeletonLoaderView(layout: layout, label: BoardUpdateStatus.workingLabel)
            view.frame = CGRect(origin: .zero, size: size)
            view.layoutSubtreeIfNeeded()
            XCTAssertFalse(view.bones.isEmpty, "\(layout)")
            XCTAssertFalse(containsTextView(view), "\(layout) has no label view")
            XCTAssertFalse(containsText(view.layer), "\(layout) draws no text")
            XCTAssertEqual(view.accessibilityLabel(), BoardUpdateStatus.workingLabel, "VoiceOver still hears the status")
        }
    }

    private func containsTextView(_ view: NSView) -> Bool {
        view is NSTextField || view.subviews.contains { containsTextView($0) }
    }

    private func containsText(_ layer: CALayer?) -> Bool {
        guard let layer else { return false }
        if layer is CATextLayer { return true }
        return (layer.sublayers ?? []).contains { containsText($0) } || containsText(layer.mask)
    }

    func testLoaderShimmersWithoutTakingClicks() throws {
        try XCTSkipIf(RelayLayerMotion.reduceMotion, "Reduce Motion holds the shimmer still")
        let view = SkeletonLoaderView(layout: .terminal, label: "Starting Claude")
        view.frame = CGRect(x: 0, y: 0, width: 900, height: 667)
        view.layoutSubtreeIfNeeded()
        XCTAssertNil(view.hitTest(CGPoint(x: 450, y: 333)))
        XCTAssertEqual(view.accessibilityLabel(), "Starting Claude")

        // The skeleton draws in an overlay above each panel's glass.
        let sublayers = try XCTUnwrap(view.subviews.last?.layer?.sublayers)
        let bones = try XCTUnwrap(sublayers.first { $0.sublayers?.count == DotGateShiftAnimation.positions })
        XCTAssertEqual(bones.opacity, FluxDotStyle.standard.opacity, "The dots look like the Workspace tabs' hover")
        XCTAssertNil(bones.mask, "Outside a transition the whole field is there, so nothing masks it")
        view.setPresence(0.5)
        let cohorts = try XCTUnwrap(bones.mask?.sublayers as? [CAShapeLayer], "The presence cohorts mask a field in transition")
        XCTAssertEqual(cohorts.count, DotPresence.cohorts, "A layer per presence cohort")
        for cohort in cohorts {
            XCTAssertFalse(try XCTUnwrap(cohort.path).isEmpty, "Every cohort has some of the terminal's dots")
        }
        view.setPresence(1)
        XCTAssertNil(bones.mask)
        let places = try XCTUnwrap(bones.sublayers as? [CAShapeLayer], "A layer per place in a Gate Shift cell")
        for (position, dots) in places.enumerated() {
            XCTAssertFalse(try XCTUnwrap(dots.path).isEmpty, "Every place in the cell has some of the terminal's dots")
            XCTAssertEqual(dots.fillColor, SkeletonLoaderView.boneHighlightColor.cgColor, "Dots are the highlight; only their opacity moves")
            let gate = try XCTUnwrap(dots.animation(forKey: SkeletonLoaderView.shimmerKey) as? CAKeyframeAnimation)
            XCTAssertEqual(gate.keyPath, "opacity")
            XCTAssertEqual(gate.calculationMode, .linear, "Dots glide between levels at the display rate")
            XCTAssertEqual(gate.repeatCount, .infinity)
            XCTAssertEqual(gate.duration, 1.6 / 1.8, accuracy: 0.001, "Dotm's 1.6 s cycle at speed 1.8")
            XCTAssertEqual(gate.keyTimes?.map(\.doubleValue), DotGateShiftAnimation.keyTimes)
            XCTAssertEqual(gate.values as? [Float], DotGateShiftAnimation.loopValues[position], "Place \(position) plays its own levels")
            XCTAssertEqual(gate.timeOffset, 0, "Every place starts the cycle together, so the cells stay in step")
        }
        let outline = try XCTUnwrap(sublayers.last as? CAShapeLayer)
        XCTAssertEqual(outline.opacity, SkeletonLoaderView.outlineOpacity, "Borders keep their faint look")
        XCTAssertFalse(try XCTUnwrap(outline.path).isEmpty, "The terminal has an outline")
        XCTAssertNil(outline.fillColor)
        XCTAssertEqual(outline.strokeColor, SkeletonLoaderView.boneBaseColor.cgColor)
        XCTAssertEqual(outline.lineWidth, SkeletonLoaderView.outlineWidth)
        XCTAssertNil(outline.animation(forKey: SkeletonLoaderView.shimmerKey), "Outlines stay still")
    }

    func testFilledBonesAreDrawnAsDotMatrices() {
        let pitch = SkeletonLoaderView.dotPitch
        let dotRadius = SkeletonLoaderView.dotDiameter / 2
        let glyph = NotchStatusGlyph.neutral.dots
        for dot in glyph {
            XCTAssertEqual(dot.diameter, SkeletonLoaderView.dotDiameter, "The dots are the notch glyph's size")
        }
        let glyphColumns = Set(glyph.map(\.x)).sorted()
        XCTAssertEqual(glyphColumns[1] - glyphColumns[0], pitch, "On the glyph's grid")

        let bar = CGRect(x: 10, y: 20, width: 100, height: 10)
        let barDots = SkeletonLoaderView.dots(in: bar, cornerRadius: 5).map(\.centre)
        XCTAssertEqual(Set(barDots.map(\.y)).count, 2, "A text bar is two rows of dots")
        let firstRow = barDots.filter { $0.y == barDots[0].y }.map(\.x).sorted()
        for (left, right) in zip(firstRow, firstRow.dropFirst()) {
            XCTAssertEqual(right - left, pitch, accuracy: 0.001)
        }
        for dot in barDots {
            XCTAssertTrue(bar.insetBy(dx: dotRadius - 0.001, dy: dotRadius - 0.001).contains(dot), "\(dot)")
        }

        let iconDots = SkeletonLoaderView.dots(in: CGRect(x: 0, y: 0, width: 24, height: 24), cornerRadius: 8)
        XCTAssertEqual(iconDots.count, 5 * 5 - 4, "A rounded icon drops its corner dots")
    }

    func testDotsRoundTheirCornersLikeTheirShape() {
        let pitch = SkeletonLoaderView.dotPitch
        // A Workspace tab: the corner dots drop so the dots round like the
        // selected tab's fill.
        let tab = SkeletonLoaderView.dots(in: CGRect(x: 0, y: 0, width: 60, height: 24), cornerRadius: 6).map(\.centre)
        let xs = Set(tab.map(\.x)).sorted(), ys = Set(tab.map(\.y)).sorted()
        XCTAssertEqual(tab.count, xs.count * ys.count - 4, "Only the four corner dots drop")
        for corner in [CGPoint(x: xs.first!, y: ys.first!), CGPoint(x: xs.last!, y: ys.first!),
                       CGPoint(x: xs.first!, y: ys.last!), CGPoint(x: xs.last!, y: ys.last!)] {
            XCTAssertFalse(tab.contains(corner), "\(corner)")
        }
        XCTAssertTrue(tab.contains(CGPoint(x: xs.first! + pitch, y: ys.first!)))

        let avatar = SkeletonLoaderView.dots(in: CGRect(x: 0, y: 0, width: 24, height: 24), cornerRadius: 12)
        XCTAssertEqual(avatar.count, 5 * 5 - 4, "A round avatar stays round rather than a diamond")

        let bar = SkeletonLoaderView.dots(in: CGRect(x: 0, y: 0, width: 100, height: 10), cornerRadius: 5)
        XCTAssertEqual(bar.count, 2 * 20, "Two rows are too few to round, so a text bar keeps every dot")
    }

    func testGateShiftOpacityFollowsDotmCircular7() {
        // DotmCircular7's resolver, written out again from its source
        // (github.com/zzzzshawn/matrix at e30b80a9).
        func reference(row: Int, col: Int, phase: Double) -> Double {
            let x = Double(col - 2), y = Double(row - 2)
            let t = phase * Double.pi * 2
            let ring = (x * x + y * y).squareRoot()
            let angle = atan2(y, x)
            let petalWave = 0.5 + 0.5 * cos(5 * angle - t * 1.7)
            let ringWave = 0.5 + 0.5 * cos(ring * 3.3 - t * 1.2)
            let chordWave = 0.5 + 0.5 * cos((x + y) * 1.6 + t * 1.35)
            let blend = 0.68 * pow(petalWave, 2.2) + 0.22 * ringWave + 0.1 * chordWave
            return 0.08 + (0.92 - 0.08) * blend
        }
        for row in 0..<5 {
            for column in 0..<5 {
                for phase in [0, 0.1, 0.25, 0.5, 0.731, 0.999] {
                    XCTAssertEqual(Double(DotGateShiftAnimation.opacity(column: column, row: row, phase: phase)),
                                   reference(row: row, col: column, phase: phase), accuracy: 0.0001,
                                   "Row \(row) column \(column) at \(phase)")
                }
            }
        }
        // Spot values worked by hand from the formula: the centre dot at the
        // start of the cycle has every wave at its crest, and half a cycle
        // on the waves stand at 0.602, 0.095 and 0.273.
        XCTAssertEqual(DotGateShiftAnimation.opacity(column: 2, row: 2, phase: 0), 0.92, accuracy: 0.0001)
        XCTAssertEqual(DotGateShiftAnimation.opacity(column: 2, row: 2, phase: 0.5), 0.4643, accuracy: 0.0005)
        XCTAssertEqual(DotGateShiftAnimation.cycle, 1.6 / 1.8, accuracy: 0.0001, "Dotm's 1,600 ms at its default speed of 1.8")

        // The keyframes are the formula sampled evenly from the start of
        // the cycle to its end.
        XCTAssertEqual(DotGateShiftAnimation.keyTimes.first, 0)
        XCTAssertEqual(DotGateShiftAnimation.keyTimes.last, 1)
        XCTAssertEqual(DotGateShiftAnimation.loopValues.count, 25)
        for (position, values) in DotGateShiftAnimation.loopValues.enumerated() {
            XCTAssertEqual(values.count, DotGateShiftAnimation.keyTimes.count)
            for (value, phase) in zip(values, DotGateShiftAnimation.keyTimes) {
                XCTAssertEqual(Double(value), reference(row: position / 5, col: position % 5, phase: phase), accuracy: 0.0001)
                XCTAssertGreaterThanOrEqual(value, 0.08 - 0.0001)
                XCTAssertLessThanOrEqual(value, 0.92 + 0.0001)
            }
            XCTAssertEqual(DotGateShiftAnimation.restingOpacity(forPosition: position), values[0],
                           "Held still, a dot shows the start of the cycle, as Dotm does under Reduce Motion")
        }
        let ends = DotGateShiftAnimation.loopValues.map { abs($0[0] - $0[DotGateShiftAnimation.steps]) }
        XCTAssertGreaterThan(ends.max() ?? 0, 0.2, "The cycle ends away from its start: the jump back is the shift")
    }

    func testReduceMotionShowsThePatternStill() throws {
        let layers = (0..<DotGateShiftAnimation.positions).map { _ in CAShapeLayer() }
        DotGateShiftAnimation.run(on: layers, reduceMotion: false)
        XCTAssertTrue(layers.allSatisfy { $0.animation(forKey: SkeletonLoaderView.shimmerKey) != nil })

        // Turning Reduce Motion on stops the pattern where Dotm rests it:
        // at the start of the cycle, each dot at its own brightness.
        DotGateShiftAnimation.run(on: layers, reduceMotion: true)
        for (position, layer) in layers.enumerated() {
            XCTAssertNil(layer.animation(forKey: SkeletonLoaderView.shimmerKey), "Place \(position) holds still")
            XCTAssertEqual(layer.opacity, DotGateShiftAnimation.opacity(column: position % 5, row: position / 5, phase: 0))
        }
        XCTAssertGreaterThan(Set(layers.map(\.opacity)).count, 10, "Still a pattern, not a flat fill")
    }

    func testFieldsAreTiledWithGateShiftCells() {
        // A 5 by 5 square is one cell, its places counted row by row.
        let square = SkeletonLoaderView.dots(in: CGRect(x: 0, y: 0, width: 24, height: 24), cornerRadius: 0)
        XCTAssertEqual(square.count, 25)
        let rows = Dictionary(grouping: square) { $0.centre.y }.sorted { $0.key < $1.key }.map(\.value)
        XCTAssertEqual(rows.map { $0.sorted { $0.centre.x < $1.centre.x }.map(\.gatePosition) }, [
            [0, 1, 2, 3, 4],
            [5, 6, 7, 8, 9],
            [10, 11, 12, 13, 14],
            [15, 16, 17, 18, 19],
            [20, 21, 22, 23, 24],
        ])

        // A wider field repeats the cell every five columns and rows.
        let field = SkeletonLoaderView.dots(in: CGRect(x: 0, y: 0, width: 200, height: 60), cornerRadius: 0)
        XCTAssertEqual(Set(field.map(\.gatePosition)), Set(0..<DotGateShiftAnimation.positions))
        let pitch = SkeletonLoaderView.dotPitch
        for dot in field {
            let across = CGPoint(x: dot.centre.x + 5 * pitch, y: dot.centre.y)
            let down = CGPoint(x: dot.centre.x, y: dot.centre.y + 5 * pitch)
            for neighbour in field where neighbour.centre == across || neighbour.centre == down {
                XCTAssertEqual(neighbour.gatePosition, dot.gatePosition, "\(dot.centre) and \(neighbour.centre) share a place")
            }
        }
        XCTAssertEqual(DotGateShiftAnimation.position(column: -1, row: -1), 24, "Cells tile on past the origin")
    }

    func testCellsLineUpAcrossBones() {
        let upper = SkeletonLoaderView.dots(in: CGRect(x: 0, y: 2, width: 24, height: 8), cornerRadius: 0)
        let lower = SkeletonLoaderView.dots(in: CGRect(x: 0, y: 12, width: 24, height: 8), cornerRadius: 0)
        XCTAssertNotEqual(upper.map(\.gatePosition), lower.map(\.gatePosition),
                          "Bones at different heights show different rows of the cell")
        for dot in lower {
            let column = Int((dot.centre.x / SkeletonLoaderView.dotPitch).rounded())
            let row = Int((dot.centre.y / SkeletonLoaderView.dotPitch).rounded())
            XCTAssertEqual(dot.gatePosition, DotGateShiftAnimation.position(column: column, row: row),
                           "Cells count from the loader's grid, not the bone's")
        }
    }

    func testHoverBackgroundFillsItsRoundedShapeWithShimmeringDots() throws {
        let view = FluxDotsView(cornerRadius: 6, style: .standard)
        view.frame = CGRect(x: 0, y: 0, width: 120, height: 24)
        view.layoutSubtreeIfNeeded()
        XCTAssertNil(view.hitTest(CGPoint(x: 60, y: 12)), "Clicks reach the item underneath")
        XCTAssertEqual(view.dots.container.opacity, 1, "Hover dots are opaque so they show on dark backgrounds")
        var dotCount = 0
        var dotRects: [CGRect] = []
        for (position, layer) in view.dots.patternLayers.enumerated() {
            let path = try XCTUnwrap(layer.path)
            XCTAssertFalse(path.isEmpty, "A tab is a cell tall, so every place has dots")
            dotCount += path.componentsSeparated().count
            dotRects += path.componentsSeparated().map(\.boundingBoxOfPath)
            XCTAssertTrue(view.bounds.contains(path.boundingBoxOfPath), "Place \(position) stays inside the item")
            XCTAssertEqual(layer.fillColor, FluxDotStyle.standard.highlight.cgColor, "In the hover colour")
            if RelayLayerMotion.reduceMotion {
                XCTAssertNil(layer.animation(forKey: SkeletonLoaderView.shimmerKey))
                XCTAssertEqual(layer.opacity, DotGateShiftAnimation.restingOpacity(forPosition: position),
                               "Reduce Motion shows the pattern still")
            } else {
                let gate = try XCTUnwrap(layer.animation(forKey: SkeletonLoaderView.shimmerKey) as? CAKeyframeAnimation,
                                         "Place \(position) shimmers")
                XCTAssertEqual(gate.values as? [Float], DotGateShiftAnimation.loopValues[position], "With Gate Shift's levels")
            }
        }
        XCTAssertEqual(dotCount, SkeletonLoaderView.dots(in: view.bounds, cornerRadius: 6).count, "Every dot is drawn once")

        // The presence cohorts mask a field in transition: between them
        // they cover every dot's square once, so a dot shows whole or not
        // at all.
        XCTAssertNil(view.dots.container.mask, "A field that is all there wears no mask")
        view.dots.setPresence(0.5)
        let mask = try XCTUnwrap(view.dots.container.mask)
        XCTAssertEqual(mask.frame, view.bounds)
        XCTAssertEqual(mask.sublayers as? [CAShapeLayer], view.dots.cohortLayers)
        let covered = try view.dots.cohortLayers.flatMap { try XCTUnwrap($0.path).componentsSeparated().map(\.boundingBoxOfPath) }
        XCTAssertEqual(covered.count, dotCount)
        XCTAssertEqual(Set(covered.map { "\($0)" }), Set(dotRects.map { "\($0)" }))
    }

    func testDotsLandOnWholePixelsLikeTheGlyph() throws {
        // A tab's width follows its label, so its dots rarely start on a
        // whole pixel; half a pixel off, they blur and look smaller.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = FluxDotsView(cornerRadius: 6, style: .standard)
        view.frame = CGRect(x: 10.25, y: 20.25, width: 63.25, height: 24)
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        let diameter = try XCTUnwrap(NotchStatusGlyph.neutral.dots.first).diameter
        for layer in view.dots.patternLayers {
            for dot in try XCTUnwrap(layer.path).componentsSeparated() {
                let rect = dot.boundingBoxOfPath
                let pixels = window.convertToBacking(view.convert(rect, to: nil))
                for edge in [pixels.minX, pixels.minY, pixels.maxX, pixels.maxY] {
                    XCTAssertEqual(edge, edge.rounded(), accuracy: 0.001, "\(rect) sits on whole pixels")
                }
                XCTAssertEqual(rect.width, diameter, accuracy: 0.001, "The glyph's dot size")
                XCTAssertEqual(rect.height, diameter, accuracy: 0.001, "The glyph's dot size")
            }
        }
    }

    func testLabelChangesReachVoiceOver() {
        let view = SkeletonLoaderView(layout: .terminal, label: "Updating Codex")
        view.setLabel("Starting Codex")
        XCTAssertEqual(view.accessibilityLabel(), "Starting Codex")
    }

    func testLoaderLabelsHaveNoEllipsis() {
        XCTAssertFalse(BoardUpdateStatus.workingLabel.contains("…"))
        XCTAssertFalse(BoardUpdateStatus.workingLabel.hasSuffix("..."))
    }

    func testDotsAreDealtIntoScatteredFixedCohorts() {
        let bar = SkeletonLoaderView.dots(in: CGRect(x: 0, y: 0, width: 200, height: 60), cornerRadius: 0)
        XCTAssertEqual(Set(bar.map(\.cohort)).count, DotPresence.cohorts, "A panel-sized field uses every cohort")
        XCTAssertEqual(bar.map(\.cohort), SkeletonLoaderView.dots(in: CGRect(x: 0, y: 0, width: 200, height: 60), cornerRadius: 0).map(\.cohort),
                       "The deal is fixed, so a relayout never reshuffles the field")
        let columns = Dictionary(grouping: bar) { $0.centre.x }.values
        let stripes = columns.filter { Set($0.map(\.cohort)).count == 1 }.count
        XCTAssertLessThan(stripes, columns.count / 8, "Cohorts scatter rather than form stripes")
        for cohort in 0..<DotPresence.cohorts {
            let members = bar.filter { $0.cohort == cohort }
            XCTAssertGreaterThan(members.count, 0)
            XCTAssertGreaterThanOrEqual(Set(members.map(\.centre.x)).count * 2, members.count,
                                        "Cohort \(cohort) spreads across columns rather than clumping")
            XCTAssertGreaterThan(Set(members.map(\.centre.y)).count, 1, "Cohort \(cohort) spans rows")
        }
    }

    func testPresenceFadesCohortsInTurnAndBackOut() {
        for cohort in 0..<DotPresence.cohorts {
            XCTAssertEqual(DotPresence.opacity(ofCohort: cohort, presence: 0), 0, "Nothing is there at 0")
            XCTAssertEqual(DotPresence.opacity(ofCohort: cohort, presence: 1), 1, "Everything is there at 1")
        }
        XCTAssertEqual(DotPresence.opacity(ofCohort: 0, presence: DotPresence.fade / 2), 0.5, accuracy: 0.0001,
                       "The first cohort is halfway through its brief fade")
        XCTAssertEqual(DotPresence.opacity(ofCohort: DotPresence.cohorts - 1, presence: 0.2), 0, "The last has not started")
        let last = DotPresence.window(ofCohort: DotPresence.cohorts - 1)
        XCTAssertLessThanOrEqual(last.end, 1, "The last cohort finishes within the sweep")
        XCTAssertGreaterThan(last.end, 0.95, "And close to its end, so the sweep is spread evenly")
        let midFade = (0..<DotPresence.cohorts).filter {
            let opacity = DotPresence.opacity(ofCohort: $0, presence: 0.5)
            return opacity > 0 && opacity < 1
        }.count
        XCTAssertLessThanOrEqual(midFade, 4, "Only a few cohorts fade at once, so dots arrive one by one rather than as a block")
        var previous = DotPresence.window(ofCohort: 0)
        for cohort in 1..<DotPresence.cohorts {
            let window = DotPresence.window(ofCohort: cohort)
            XCTAssertGreaterThan(window.start, previous.start, "Each cohort starts after the last")
            XCTAssertLessThan(window.start, previous.end, "And overlaps it, so the field fills continuously")
            previous = window
        }
    }

    func testSettingPresenceShowsThatShareOfTheDotsAtOnce() {
        let view = FluxDotsView(cornerRadius: 6, style: .standard)
        view.frame = CGRect(x: 0, y: 0, width: 120, height: 24)
        view.layoutSubtreeIfNeeded()
        view.dots.setPresence(0)
        XCTAssertTrue(view.dots.cohortLayers.allSatisfy { $0.opacity == 0 }, "Gone")
        view.dots.setPresence(0.5)
        let halfway = view.dots.cohortLayers.map(\.opacity)
        XCTAssertEqual(halfway.first, 1, "The first cohort has fully arrived")
        XCTAssertEqual(halfway.last, 0, "The last has not started")
        XCTAssertTrue(halfway.contains { $0 > 0 && $0 < 1 }, "Some are mid-fade")
        XCTAssertEqual(halfway, (0..<DotPresence.cohorts).map { DotPresence.opacity(ofCohort: $0, presence: 0.5) })
        view.dots.setPresence(1)
        XCTAssertTrue(view.dots.cohortLayers.allSatisfy { $0.opacity == 1 }, "All there")
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.dots.cohortLayers.allSatisfy { $0.opacity == 1 }, "A relayout keeps the presence")
    }

    func testAnimatedPresenceStaggersTheCohortsAndReversesOnTheWayOut() throws {
        let view = FluxDotsView(cornerRadius: 6, style: .standard)
        view.frame = CGRect(x: 0, y: 0, width: 120, height: 24)
        view.layoutSubtreeIfNeeded()
        view.dots.setPresence(0)
        let duration: TimeInterval = 1
        view.dots.animatePresence(to: 1, duration: duration)
        var begins: [CFTimeInterval] = []
        for (cohort, layer) in view.dots.cohortLayers.enumerated() {
            let fade = try XCTUnwrap(layer.animation(forKey: FluxDotLayers.presenceKey) as? CABasicAnimation)
            XCTAssertEqual(fade.keyPath, "opacity")
            XCTAssertEqual(fade.fromValue as? Float, 0)
            XCTAssertEqual(fade.toValue as? Float, 1)
            XCTAssertEqual(fade.duration, DotPresence.fade * duration, accuracy: 0.0001, "Each cohort fades over its slice")
            XCTAssertEqual(fade.fillMode, .both, "It waits unseen for its turn and stays once in")
            XCTAssertEqual(layer.opacity, 1, "The model value is where it ends up")
            begins.append(fade.beginTime)
            if cohort > 0 {
                XCTAssertGreaterThan(fade.beginTime, begins[cohort - 1], "Cohort \(cohort) starts after the last")
            }
        }
        XCTAssertEqual(begins.last! - begins.first!, DotPresence.window(ofCohort: DotPresence.cohorts - 1).start * duration,
                       accuracy: 0.0001, "The last cohort starts where its slice of the sweep begins")

        view.dots.animatePresence(to: 0, duration: duration)
        var outBegins: [CFTimeInterval] = []
        for layer in view.dots.cohortLayers {
            let fade = try XCTUnwrap(layer.animation(forKey: FluxDotLayers.presenceKey) as? CABasicAnimation)
            XCTAssertEqual(fade.fromValue as? Float, 1)
            XCTAssertEqual(fade.toValue as? Float, 0)
            XCTAssertEqual(layer.opacity, 0)
            outBegins.append(fade.beginTime)
        }
        for (earlier, later) in zip(outBegins, outBegins.dropFirst()) {
            XCTAssertGreaterThan(earlier, later, "The last cohort to arrive leaves first")
        }

        let done = expectation(description: "Zero-length presence change completes at once")
        view.dots.animatePresence(to: 1, duration: 0) { done.fulfill() }
        wait(for: [done], timeout: 1)
        XCTAssertTrue(view.dots.cohortLayers.allSatisfy { $0.opacity == 1 && $0.animation(forKey: FluxDotLayers.presenceKey) == nil })
    }

    func testTheMaskComesOffOnceAFieldIsAllThere() {
        // In a window, so the sweeps take their time: outside one, Core
        // Animation reports them finished at once.
        let window = NSWindow(contentRect: CGRect(x: -5_000, y: -5_000, width: 200, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = FluxDotsView(cornerRadius: 6, style: .standard)
        view.frame = CGRect(x: 0, y: 0, width: 120, height: 24)
        window.contentView?.addSubview(view)
        window.orderFront(nil)
        view.layoutSubtreeIfNeeded()
        view.dots.setPresence(0)
        XCTAssertTrue(view.dots.container.isHidden, "A field with no dots there draws nothing")
        view.dots.setPresence(0.5)
        XCTAssertNotNil(view.dots.container.mask, "A field with dots away is masked by its cohorts")
        XCTAssertFalse(view.dots.container.isHidden)
        view.dots.setPresence(0)

        let arrived = expectation(description: "The dots arrive")
        view.dots.animatePresence(to: 1, duration: 0.05) { arrived.fulfill() }
        XCTAssertNotNil(view.dots.container.mask, "Masked while the dots arrive")
        XCTAssertFalse(view.dots.container.isHidden, "And showing")
        wait(for: [arrived], timeout: 2)
        XCTAssertNil(view.dots.container.mask, "All there, so the pattern runs unmasked")
        XCTAssertFalse(view.dots.container.isHidden)

        let left = expectation(description: "The dots leave")
        view.dots.animatePresence(to: 0, duration: 0.05) { left.fulfill() }
        XCTAssertNotNil(view.dots.container.mask, "Masked while the dots leave")
        XCTAssertFalse(view.dots.container.isHidden, "Showing until the last has gone")
        wait(for: [left], timeout: 2)
        XCTAssertTrue(view.dots.container.isHidden, "Hidden once they have all gone")

        // A sweep overtaken by newer ones leaves the mask to them: when the
        // first arrival's end is reported, the dots are on their way back.
        view.dots.setPresence(0)
        var hasReturned = false
        let overtaken = expectation(description: "The overtaken arrival finishes")
        let returned = expectation(description: "The last arrival finishes")
        view.dots.animatePresence(to: 1, duration: 0.5) {
            if !hasReturned {
                XCTAssertNotNil(view.dots.container.mask, "Still masked while the newest sweep runs")
            }
            overtaken.fulfill()
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        view.dots.animatePresence(to: 0, duration: 0.5)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        view.dots.animatePresence(to: 1, duration: 0.5) {
            hasReturned = true
            returned.fulfill()
        }
        wait(for: [overtaken, returned], timeout: 5)
        XCTAssertNil(view.dots.container.mask)
        XCTAssertFalse(view.dots.container.isHidden)
    }

    func testHoverDotsDisintegrateOutAsWellAsIn() throws {
        let view = FluxDotsView(cornerRadius: 8, style: .standard)
        view.setVisible(false, animated: false)
        view.frame = CGRect(x: 0, y: 0, width: 120, height: 32)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.dots.cohortLayers.allSatisfy { $0.opacity == 0 }, "Hidden until hovered")
        XCTAssertFalse(view.dots.isShimmering, "A hidden fill costs no frames")

        view.setVisible(true)
        XCTAssertTrue(view.dots.isShimmering)
        XCTAssertTrue(view.dots.cohortLayers.allSatisfy { $0.animation(forKey: FluxDotLayers.presenceKey) != nil })

        view.setVisible(false)
        for layer in view.dots.cohortLayers {
            let fade = try XCTUnwrap(layer.animation(forKey: FluxDotLayers.presenceKey) as? CABasicAnimation, "Leaving animates too")
            XCTAssertEqual(fade.toValue as? Float, 0)
        }
    }
}
