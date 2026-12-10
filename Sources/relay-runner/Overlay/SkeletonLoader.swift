import AppKit
import QuartzCore
import SwiftUI

/// What a skeleton loader stands in for.
enum SkeletonLoaderLayout: Equatable {
    /// The Workspace board, with its columns starting `columnTop` points
    /// below the loader's top edge.
    case board(columnTop: CGFloat)
    /// A provider session in the embedded terminal.
    case terminal
    /// The Note taker: the notes in their panel beside the panel that
    /// chats with the library.
    case notes
    /// RR-627: the Digests tab: the digests in their panel beside the panel
    /// that shows the open digest.
    case digests
    /// The Settings tab: the categories, their settings, and the agent cards.
    case settings
    /// The chat that fills an open note's or ticket's pane while the note
    /// or ticket opens.
    case chat
}

/// A placeholder shape in a skeleton loader.
struct SkeletonBone: Equatable {
    enum Style: Equatable {
        case fill
        case outline
    }

    var rect: CGRect
    var radius: CGFloat
    var style: Style
}

/// A dot in a filled bone.
struct SkeletonDot: Equatable {
    var centre: CGPoint
    /// The dot's place in its Gate Shift cell, from 0 to 24 row by row.
    var gatePosition: Int
    /// Which cohort the dot arrives and leaves with when the field
    /// disintegrates in or out.
    var cohort: Int
}

/// A loading state that sketches the screen it stands in for: bare shapes
/// that shimmer. It shows no text; its label is for VoiceOver only.
///
/// Filled bones are drawn as a dot matrix, a grid of round dots; outlines
/// stay solid lines. The dots play Gate Shift: the grid is tiled with cells
/// five dots a side, and in each the dots light in crisp groups that shift
/// like a shutter.
///
/// The pattern is a Core Animation keyframe animation on each cell place's
/// layer, so it runs on the render server without per-frame work on the
/// main thread. Reduce Motion holds it still.
final class SkeletonLoaderView: NSView {
    // Graphical "RR" neutrals: bones rest at neutral-3 and light to neutral-5.
    static let boneBaseColor = GraphicalTheme.neutral3NSColor
    static let boneHighlightColor = GraphicalTheme.neutral5NSColor
    static let outlineWidth: CGFloat = 1.5
    /// The outlines sit back at a third opacity.
    static let outlineOpacity: Float = 0.33
    /// The dots sit on the notch glyph's grid, at its dot size.
    static let dotPitch: CGFloat = 5
    static let dotDiameter: CGFloat = 3
    static let shimmerKey = "skeletonShimmer"

    let skeleton: SkeletonLoaderLayout

    /// Each panel's frosted glass, under the overlay that draws the rest.
    private var panelGlassViews: [PanelGlassNSView] = []
    private let overlay = SkeletonOverlayView()
    private let panelsLayer = CAShapeLayer()
    /// The glass edge on each panel, as the real panels carry it.
    private let panelRimsLayer = CALayer()
    private let dots = FluxDotLayers()
    private let outlineLayer = CAShapeLayer()

    private(set) var bones: [SkeletonBone] = []

    override var isFlipped: Bool { true }

    init(layout: SkeletonLoaderLayout, label: String) {
        self.skeleton = layout
        super.init(frame: .zero)
        wantsLayer = true
        overlay.wantsLayer = true
        addSubview(overlay)
        let layer = overlay.layer

        panelsLayer.fillColor = BoardDarkSurfaceStyle.panelFillNSColor.cgColor
        panelsLayer.strokeColor = BoardDarkSurfaceStyle.borderNSColor.cgColor
        panelsLayer.lineWidth = 1
        layer?.addSublayer(panelsLayer)
        layer?.addSublayer(panelRimsLayer)

        layer?.addSublayer(dots.container)
        outlineLayer.fillColor = nil
        outlineLayer.strokeColor = Self.boneBaseColor.cgColor
        outlineLayer.lineWidth = Self.outlineWidth
        outlineLayer.opacity = Self.outlineOpacity
        layer?.addSublayer(outlineLayer)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        bones = Self.bones(for: skeleton, in: bounds)

        overlay.frame = bounds
        layoutPanelGlass()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let panels = CGMutablePath()
        for panel in Self.panels(for: skeleton, in: bounds) {
            panels.addRoundedRect(in: panel.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 16, cornerHeight: 16)
        }
        panelsLayer.frame = bounds
        panelsLayer.path = panels
        panelRimsLayer.frame = bounds
        panelRimsLayer.sublayers = Self.panels(for: skeleton, in: bounds).map(Self.panelRim)
        let outlines = CGMutablePath()
        for bone in bones where bone.style == .outline {
            let inset = Self.outlineWidth / 2
            outlines.addRoundedRect(
                in: bone.rect.insetBy(dx: inset, dy: inset),
                cornerWidth: bone.radius,
                cornerHeight: bone.radius
            )
        }
        outlineLayer.frame = bounds
        outlineLayer.path = outlines
        CATransaction.commit()

        dots.fill(bones.filter { $0.style == .fill }.map { ($0.rect, $0.radius) }, in: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    /// The panels frost the desktop as the real ones do. The shell spans the
    /// top of the window, so a panel's place in it is its distance from there.
    private func layoutPanelGlass() {
        let panels = Self.panels(for: skeleton, in: bounds)
        while panelGlassViews.count > panels.count { panelGlassViews.removeLast().removeFromSuperview() }
        while panelGlassViews.count < panels.count {
            let view = PanelGlassNSView(cornerRadius: 16)
            addSubview(view, positioned: .below, relativeTo: overlay)
            panelGlassViews.append(view)
        }
        let windowTop = window?.contentView?.bounds.height
        for (view, panel) in zip(panelGlassViews, panels) {
            view.frame = panel
            if let windowTop {
                view.shellTop = windowTop - convert(panel, to: nil).maxY
            }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    /// Changes what VoiceOver announces.
    func setLabel(_ label: String) {
        setAccessibilityLabel(label)
    }

    /// Shows the share of the dots present, from 0 (none) to 1 (all), at
    /// once; SwiftUI drives this frame by frame through the disintegrate
    /// transition.
    func setPresence(_ presence: Double) {
        dots.setPresence(presence)
    }

    /// Disintegrates the dots in (to 1) or out (to 0) over `duration`.
    func animatePresence(to presence: Double, duration: TimeInterval, completion: (() -> Void)? = nil) {
        dots.animatePresence(to: presence, duration: duration, completion: completion)
    }

    /// One panel's glass edge: the rim gradient across the panel, showing
    /// only through a hairline along its border.
    private static func panelRim(for panel: CGRect) -> CALayer {
        let rim = CAGradientLayer()
        rim.frame = panel
        rim.startPoint = CGPoint(x: 0, y: 0)
        rim.endPoint = CGPoint(x: 1, y: 1)
        rim.colors = BoardDarkSurfaceStyle.glassRimStops.map { NSColor($0.color).cgColor }
        rim.locations = BoardDarkSurfaceStyle.glassRimStops.map { NSNumber(value: Double($0.location)) }
        let hairline = CAShapeLayer()
        hairline.frame = rim.bounds
        hairline.fillColor = nil
        hairline.strokeColor = NSColor.black.cgColor
        hairline.lineWidth = 1
        hairline.path = CGPath(
            roundedRect: rim.bounds.insetBy(dx: 0.5, dy: 0.5),
            cornerWidth: 16,
            cornerHeight: 16,
            transform: nil
        )
        rim.mask = hairline
        return rim
    }

    // MARK: Dots

    /// A filled bone's dots: a grid centred in it, whose own corners round
    /// like the bone's. The area the dot centres span is the bone scaled
    /// down, corner radius included, and a dot stays if it touches that
    /// rounded area, so the corner dots drop where the bone curves. Two
    /// rows or columns are too few to show a curve, so they keep every
    /// dot. The Gate Shift cells count from the loader's corner rather than
    /// the bone's, so every bone sits on one tiling.
    static func dots(in rect: CGRect, cornerRadius: CGFloat) -> [SkeletonDot] {
        let columns = max(1, Int(((rect.width - dotDiameter) / dotPitch).rounded(.down)) + 1)
        let rows = max(1, Int(((rect.height - dotDiameter) / dotPitch).rounded(.down)) + 1)
        let left = rect.midX - CGFloat(columns - 1) * dotPitch / 2
        let top = rect.midY - CGFloat(rows - 1) * dotPitch / 2
        let span = CGRect(
            x: left,
            y: top,
            width: CGFloat(columns - 1) * dotPitch,
            height: CGFloat(rows - 1) * dotPitch
        )
        let scale = rect.width > 0 && rect.height > 0 ? min(span.width / rect.width, span.height / rect.height) : 0
        let corner = rows < 3 || columns < 3
            ? 0
            : min(cornerRadius * scale, span.width / 2, span.height / 2)
        let core = span.insetBy(dx: corner, dy: corner)
        var dots: [SkeletonDot] = []
        for row in 0..<rows {
            for column in 0..<columns {
                let point = CGPoint(x: left + CGFloat(column) * dotPitch, y: top + CGFloat(row) * dotPitch)
                let dx = max(core.minX - point.x, point.x - core.maxX, 0)
                let dy = max(core.minY - point.y, point.y - core.maxY, 0)
                if hypot(dx, dy) <= corner + dotDiameter / 2 {
                    let loaderColumn = Int((point.x / dotPitch).rounded())
                    let loaderRow = Int((point.y / dotPitch).rounded())
                    dots.append(SkeletonDot(
                        centre: point,
                        gatePosition: DotGateShiftAnimation.position(column: loaderColumn, row: loaderRow),
                        cohort: DotPresence.cohort(column: loaderColumn, row: loaderRow)
                    ))
                }
            }
        }
        return dots
    }

    // MARK: Geometry

    /// The surfaces behind the bones: the board's columns; the list and
    /// chat panels of the Note taker; or the Settings
    /// categories, settings and four agent cards. The terminal and an
    /// opening chat sit inside a panel already, so they need none.
    static func panels(for layout: SkeletonLoaderLayout, in bounds: CGRect) -> [CGRect] {
        switch layout {
        case .board(let top):
            return boardPanels(columnTop: top, in: bounds)
        case .terminal, .chat:
            return []
        case .notes, .digests:
            return listAndChatPanels(in: bounds)
        case .settings:
            let gridWidth = SettingsAgentCardLayout.width(availableWidth: bounds.width)
            let spacing = BoardSurfaceLayout.columnSpacing
            let sidebarWidth = BoardSurfaceLayout.boardColumnWidth(rowWidth: bounds.width)
            let detailWidth = bounds.width - sidebarWidth - gridWidth - spacing * 2
            guard detailWidth > 160, bounds.height > 0 else { return [] }
            let gridMinX = bounds.maxX - gridWidth
            let cards = SettingsAgentCardLayout.gridFrames(in: CGSize(width: gridWidth, height: bounds.height), spacing: spacing)
                .map { $0.offsetBy(dx: gridMinX, dy: bounds.minY) }
            return [
                CGRect(x: bounds.minX, y: bounds.minY, width: sidebarWidth, height: bounds.height),
                CGRect(x: bounds.minX + sidebarWidth + spacing, y: bounds.minY, width: detailWidth, height: bounds.height),
            ] + cards
        }
    }

    /// A list panel as wide as the board's Projects column, and a chat
    /// panel taking the rest, as the Note taker lays them out.
    private static func listAndChatPanels(in bounds: CGRect) -> [CGRect] {
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        let listWidth = BoardSurfaceLayout.boardColumnWidth(rowWidth: bounds.width)
        let detailMinX = bounds.minX + listWidth + BoardSurfaceLayout.columnSpacing
        return [
            CGRect(x: bounds.minX, y: bounds.minY, width: listWidth, height: bounds.height),
            CGRect(x: detailMinX, y: bounds.minY, width: bounds.maxX - detailMinX, height: bounds.height),
        ]
    }

    private static func boardPanels(columnTop top: CGFloat, in bounds: CGRect) -> [CGRect] {
        let padding = BoardSurfaceLayout.horizontalPadding
        let spacing = BoardSurfaceLayout.columnSpacing
        let count = CGFloat(ProgramBoardLane.allCases.count + 1)
        let width = (bounds.width - padding * 2 - spacing * (count - 1)) / count
        let height = min(
            BoardSurfaceLayout.columnHeight,
            bounds.height - top - ProgramBoardBackdropStyle.bottomPadding
        )
        guard width > 0, height > 0 else { return [] }
        return (0..<Int(count)).map { index in
            CGRect(
                x: bounds.minX + padding + CGFloat(index) * (width + spacing),
                y: bounds.minY + top,
                width: width,
                height: height
            )
        }
    }

    static func bones(for layout: SkeletonLoaderLayout, in bounds: CGRect) -> [SkeletonBone] {
        switch layout {
        case .board:
            return boardBones(panels: panels(for: layout, in: bounds))
        case .terminal:
            return terminalBones(in: bounds)
        case .notes:
            return notesBones(panels: panels(for: layout, in: bounds))
        case .digests:
            return digestsBones(panels: panels(for: layout, in: bounds))
        case .settings:
            return settingsBones(panels: panels(for: layout, in: bounds))
        case .chat:
            return chatBones(in: bounds)
        }
    }

    /// Ticket card heights for each lane, so the lanes read as different
    /// lists: a title of two lines or of one.
    private static let laneCardHeights: [[CGFloat]] = [
        [103, 103, 83, 103, 103],
        [103, 83],
        [103, 103, 83],
        [103, 83, 103, 103, 83, 103],
    ]
    /// The project names' widths in the Projects column.
    private static let projectNameWidths: [CGFloat] = [96, 132, 76]
    /// Done's Start split button; Projects' Add project split button.
    private static let startButtonWidth: CGFloat = 172
    private static let addProjectButtonWidth: CGFloat = 148

    private static func boardBones(panels: [CGRect]) -> [SkeletonBone] {
        var bones: [SkeletonBone] = []
        let control = SharedActionButtonMetrics.controlHeight
        let inset = ProgramBoardLayout.headerLeadingInset
        for (index, panel) in panels.enumerated() {
            // The column header: a title, and an action at its right.
            let headerMidY = panel.minY + ProgramBoardLayout.panelVerticalPadding
                + ProgramBoardLayout.workHeaderHeight / 2
            let overview = index == 0
            let done = index == panels.count - 1
            let actionWidth = overview ? addProjectButtonWidth : done ? startButtonWidth : control
            let titleRoom = panel.width - inset * 2 - actionWidth - 12
            bones.append(SkeletonBone(
                rect: CGRect(x: panel.minX + inset, y: headerMidY - 6, width: min(overview ? 64 : done ? 40 : 80, max(24, titleRoom)), height: 12),
                radius: 6,
                style: .fill
            ))
            if titleRoom >= 24 {
                bones.append(SkeletonBone(
                    rect: CGRect(x: panel.maxX - inset - actionWidth, y: headerMidY - control / 2, width: actionWidth, height: control),
                    radius: SharedActionButtonMetrics.cornerRadius,
                    style: .outline
                ))
            }

            if overview {
                bones.append(contentsOf: projectRowBones(in: panel))
                continue
            }
            // The ticket cards, stacked until the column ends.
            var y = panel.minY + ProgramBoardLayout.workCardTopOffset
            for height in laneCardHeights[(index - 1) % laneCardHeights.count] {
                let card = CGRect(x: panel.minX + 8, y: y, width: panel.width - 16, height: height)
                guard card.maxY <= panel.maxY - 16 else { break }
                bones.append(SkeletonBone(rect: card, radius: 14, style: .outline))
                bones.append(contentsOf: ticketCardLines(in: card))
                y = card.maxY + ProgramBoardLayout.cardSpacing
            }
        }
        return bones
    }

    /// The Projects column's rows: an icon and a name, with the Finder
    /// button at the row's end.
    private static func projectRowBones(in panel: CGRect) -> [SkeletonBone] {
        let control = SharedActionButtonMetrics.controlHeight
        var bones: [SkeletonBone] = []
        for (index, nameWidth) in projectNameWidths.enumerated() {
            let row = CGRect(
                x: panel.minX + ProgramBoardLayout.panelHorizontalPadding,
                y: panel.minY + ProgramBoardLayout.projectListTopOffset
                    + CGFloat(index) * (ProgramBoardLayout.projectRowHeight + ProgramBoardLayout.projectCardSpacing),
                width: panel.width - ProgramBoardLayout.panelHorizontalPadding * 2,
                height: ProgramBoardLayout.projectRowHeight
            )
            guard row.maxY <= panel.maxY - 16 else { break }
            let iconMinX = row.minX + ProgramBoardLayout.projectRowHorizontalInset
            let button = CGRect(
                x: row.maxX - ProgramBoardLayout.projectRowActionInset - control,
                y: row.midY - control / 2,
                width: control,
                height: control
            )
            bones.append(SkeletonBone(rect: CGRect(x: iconMinX, y: row.midY - 8, width: 16, height: 16), radius: 4, style: .fill))
            bones.append(SkeletonBone(
                rect: CGRect(x: iconMinX + 28, y: row.midY - 5, width: max(0, min(nameWidth, button.minX - 12 - iconMinX - 28)), height: 10),
                radius: 5,
                style: .fill
            ))
            bones.append(SkeletonBone(rect: button, radius: SharedActionButtonMetrics.cornerRadius, style: .outline))
        }
        return bones
    }

    /// A ticket card's id over its title of one or two lines.
    private static func ticketCardLines(in card: CGRect) -> [SkeletonBone] {
        let inset: CGFloat = 16
        let available = card.width - inset * 2
        guard available > 24 else { return [] }
        var lines = [SkeletonBone(
            rect: CGRect(x: card.minX + inset, y: card.minY + 21, width: min(48, available), height: 8),
            radius: 4,
            style: .fill
        )]
        let fractions: [Double] = card.height > 90 ? [0.88, 0.55] : [0.7]
        for (row, fraction) in fractions.enumerated() {
            lines.append(SkeletonBone(
                rect: CGRect(x: card.minX + inset, y: card.minY + 52 + CGFloat(row) * 21, width: available * fraction, height: 10),
                radius: 5,
                style: .fill
            ))
        }
        return lines
    }

    private static func terminalBones(in bounds: CGRect) -> [SkeletonBone] {
        let inset: CGFloat = 20
        let contentWidth = bounds.width - inset * 2
        guard contentWidth > 80, bounds.height > inset * 2 + 120 else { return [] }
        var bones: [SkeletonBone] = []

        // The provider's welcome box.
        let welcome = CGRect(x: bounds.minX + inset, y: bounds.minY + inset, width: min(contentWidth, 520), height: 112)
        bones.append(SkeletonBone(rect: welcome, radius: 10, style: .outline))
        for (offset, width, height) in [(26, 180, 12), (50, 280, 10), (70, 230, 10)] as [(CGFloat, CGFloat, CGFloat)] {
            bones.append(SkeletonBone(
                rect: CGRect(x: welcome.minX + 20, y: welcome.minY + offset, width: min(width, welcome.width - 40), height: height),
                radius: height / 2,
                style: .fill
            ))
        }

        // The prompt box, its footer, and the output lines above it.
        let footer = CGRect(x: bounds.minX + inset + 4, y: bounds.maxY - inset - 8, width: min(120, contentWidth), height: 8)
        let prompt = CGRect(x: bounds.minX + inset, y: footer.minY - 14 - 44, width: contentWidth, height: 44)
        let lineWidth = min(contentWidth, 640)
        var y = welcome.maxY + 24
        for fraction in [0.62, 0.48, 0.7, 0.36] as [CGFloat] {
            let line = CGRect(x: bounds.minX + inset, y: y, width: lineWidth * fraction, height: 10)
            guard line.maxY <= prompt.minY - 24 else { break }
            bones.append(SkeletonBone(rect: line, radius: 5, style: .fill))
            y += 22
        }
        guard prompt.minY > welcome.maxY + 24 else { return bones }
        bones.append(SkeletonBone(rect: prompt, radius: 10, style: .outline))
        bones.append(SkeletonBone(
            rect: CGRect(x: prompt.minX + 16, y: prompt.midY - 6, width: 10, height: 12),
            radius: 3,
            style: .fill
        ))
        bones.append(SkeletonBone(
            rect: CGRect(x: prompt.minX + 36, y: prompt.midY - 5, width: min(140, prompt.width - 52), height: 10),
            radius: 5,
            style: .fill
        ))
        bones.append(SkeletonBone(rect: footer, radius: 4, style: .fill))
        return bones
    }

    static let notesHeaderHeight: CGFloat = 60
    /// A note card: its number and date, then a title of one or two lines.
    private static let noteCardHeights: [CGFloat] = [98, 78, 98, 78, 78, 98, 78, 98]

    /// Mirrors the Note taker: "Notes" over the search and the notes, and
    /// beside them Start Notetaker over the chat with the library.
    private static func notesBones(panels: [CGRect]) -> [SkeletonBone] {
        guard panels.count == 2 else { return [] }
        let listPanel = panels[0]
        let detailPanel = panels[1]
        guard listPanel.width > 120, detailPanel.width > 160, listPanel.height > notesHeaderHeight + 120 else { return [] }
        var bones = listBones(
            in: listPanel,
            headerHeight: notesHeaderHeight,
            titleWidth: 44,
            cardHeights: noteCardHeights
        ) { card in
            // The number and date on one line, then the title.
            let inset: CGFloat = 16
            let available = card.width - inset * 2
            var lines = [
                SkeletonBone(rect: CGRect(x: card.minX + inset, y: card.minY + inset + 2, width: min(96, available), height: 8), radius: 4, style: .fill),
            ]
            let fractions: [Double] = card.height > 90 ? [0.9, 0.55] : [0.7]
            for (index, fraction) in fractions.enumerated() {
                lines.append(SkeletonBone(
                    rect: CGRect(x: card.minX + inset, y: card.minY + inset + 32 + CGFloat(index) * 20, width: available * fraction, height: 10),
                    radius: 5,
                    style: .fill
                ))
            }
            return lines
        }

        // Start Notetaker at the header's right, over the chat.
        let buttonWidth: CGFloat = 144
        bones.append(SkeletonBone(
            rect: CGRect(
                x: detailPanel.maxX - 22 - buttonWidth,
                y: detailPanel.minY + (notesHeaderHeight - SharedActionButtonMetrics.controlHeight) / 2,
                width: buttonWidth,
                height: SharedActionButtonMetrics.controlHeight
            ),
            radius: SharedActionButtonMetrics.cornerRadius,
            style: .outline
        ))
        bones.append(contentsOf: chatBones(in: chatArea(of: detailPanel, headerHeight: notesHeaderHeight)))
        return bones
    }

    /// RR-627: a digest card: its source, date and length, then a title of
    /// one or two lines.
    private static let digestCardHeights: [CGFloat] = [98, 98, 78, 98, 78, 98, 78, 98]

    /// Mirrors the Digests tab: "Digests" over the search and the digests,
    /// and beside them New digest over the empty panel's centred hint.
    private static func digestsBones(panels: [CGRect]) -> [SkeletonBone] {
        guard panels.count == 2 else { return [] }
        let listPanel = panels[0]
        let detailPanel = panels[1]
        guard listPanel.width > 120, detailPanel.width > 160, listPanel.height > notesHeaderHeight + 120 else { return [] }
        var bones = listBones(
            in: listPanel,
            headerHeight: notesHeaderHeight,
            titleWidth: 56,
            cardHeights: digestCardHeights
        ) { card in
            let inset: CGFloat = 16
            let available = card.width - inset * 2
            var lines = [
                SkeletonBone(rect: CGRect(x: card.minX + inset, y: card.minY + inset + 2, width: min(150, available), height: 8), radius: 4, style: .fill),
            ]
            let fractions: [Double] = card.height > 90 ? [0.85, 0.5] : [0.65]
            for (index, fraction) in fractions.enumerated() {
                lines.append(SkeletonBone(
                    rect: CGRect(x: card.minX + inset, y: card.minY + inset + 32 + CGFloat(index) * 20, width: available * fraction, height: 10),
                    radius: 5,
                    style: .fill
                ))
            }
            return lines
        }

        // New digest at the header's right.
        let buttonWidth: CGFloat = 124
        bones.append(SkeletonBone(
            rect: CGRect(
                x: detailPanel.maxX - 22 - buttonWidth,
                y: detailPanel.minY + (notesHeaderHeight - SharedActionButtonMetrics.controlHeight) / 2,
                width: buttonWidth,
                height: SharedActionButtonMetrics.controlHeight
            ),
            radius: SharedActionButtonMetrics.cornerRadius,
            style: .outline
        ))
        // The hint, a title over a supporting line, centred in the panel.
        let area = chatArea(of: detailPanel, headerHeight: notesHeaderHeight)
        guard area.width > 120, area.height > 40 else { return bones }
        let titleWidth = min(240, area.width - 40)
        let detailWidth = min(320, area.width - 40)
        let top = area.midY - (12 + 10 + 8) / 2
        bones.append(SkeletonBone(
            rect: CGRect(x: area.midX - titleWidth / 2, y: top, width: titleWidth, height: 12),
            radius: 6,
            style: .fill
        ))
        bones.append(SkeletonBone(
            rect: CGRect(x: area.midX - detailWidth / 2, y: top + 22, width: detailWidth, height: 8),
            radius: 4,
            style: .fill
        ))
        return bones
    }

    /// A list panel: its title in the header, then, 18 points in, a search
    /// field with its button over cards that stack until the panel ends.
    private static func listBones(
        in panel: CGRect,
        headerHeight: CGFloat,
        titleWidth: CGFloat,
        cardHeights: [CGFloat],
        cardLines: (CGRect) -> [SkeletonBone]
    ) -> [SkeletonBone] {
        var bones = [SkeletonBone(
            rect: CGRect(x: panel.minX + 22, y: panel.minY + headerHeight / 2 - 6, width: min(titleWidth, panel.width - 44), height: 12),
            radius: 6,
            style: .fill
        )]
        let list = CGRect(x: panel.minX, y: panel.minY + headerHeight, width: panel.width, height: panel.height - headerHeight)
            .insetBy(dx: 18, dy: 18)
        bones.append(contentsOf: searchBones(at: CGPoint(x: list.minX, y: list.minY), width: list.width))
        var y = list.minY + ProgramTicketPanelStyle.compactFieldHeight + 12
        for height in cardHeights {
            let card = CGRect(x: list.minX, y: y, width: list.width, height: height)
            guard card.maxY <= list.maxY else { break }
            bones.append(SkeletonBone(rect: card, radius: BoardDarkSurfaceStyle.nestedCardCornerRadius, style: .outline))
            bones.append(contentsOf: cardLines(card))
            y = card.maxY + 8
        }
        return bones
    }

    /// A field `width` wide with its square button at the end, as the list
    /// search and the chat composer are.
    private static func searchBones(at origin: CGPoint, width: CGFloat) -> [SkeletonBone] {
        let field = ProgramTicketPanelStyle.compactFieldHeight
        let button = SharedActionButtonMetrics.controlHeight
        let search = CGRect(x: origin.x, y: origin.y, width: max(0, width - 8 - button), height: field)
        return [
            SkeletonBone(rect: search, radius: SharedActionButtonMetrics.cornerRadius, style: .outline),
            SkeletonBone(
                rect: CGRect(x: search.maxX + 8, y: search.midY - button / 2, width: button, height: button),
                radius: SharedActionButtonMetrics.cornerRadius,
                style: .outline
            ),
        ]
    }

    /// Where a panel's chat sits: under the header, 20 points in.
    private static func chatArea(of panel: CGRect, headerHeight: CGFloat) -> CGRect {
        CGRect(x: panel.minX, y: panel.minY + headerHeight, width: panel.width, height: panel.height - headerHeight)
            .insetBy(dx: 20, dy: 20)
    }

    /// A chat with no messages yet: its hint, a title over a supporting
    /// line, centred above the composer at the bottom.
    private static func chatBones(in area: CGRect) -> [SkeletonBone] {
        let field = ProgramTicketPanelStyle.compactFieldHeight
        guard area.width > 120, area.height > field + 12 + 40 else { return [] }
        var bones = searchBones(at: CGPoint(x: area.minX, y: area.maxY - field), width: area.width)
        let hint = CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height - field - 12)
        let titleWidth = min(200, hint.width - 40)
        let detailWidth = min(280, hint.width - 40)
        let top = hint.midY - (12 + 10 + 8) / 2
        bones.append(SkeletonBone(
            rect: CGRect(x: hint.midX - titleWidth / 2, y: top, width: titleWidth, height: 12),
            radius: 6,
            style: .fill
        ))
        bones.append(SkeletonBone(
            rect: CGRect(x: hint.midX - detailWidth / 2, y: top + 22, width: detailWidth, height: 8),
            radius: 4,
            style: .fill
        ))
        return bones
    }

    /// The footer under the settings: its divider, padding and status line.
    static let settingsFooterHeight: CGFloat = 43

    /// Mirrors the Settings tab: "Settings" over the categories in their
    /// panel; section titles over rows of a label and a control, above the
    /// save status; and the four agent cards, each with its name and Work
    /// style picker over the orb.
    private static func settingsBones(panels: [CGRect]) -> [SkeletonBone] {
        guard panels.count == 2 + SessionAgent.allCases.count else { return [] }
        let sidebar = panels[0]
        let pane = panels[1]
        let style = SettingsContentStyle.workspace
        var bones: [SkeletonBone] = []

        // The title and the categories, placed like the board's project rows.
        bones.append(SkeletonBone(
            rect: CGRect(x: sidebar.minX + 22, y: sidebar.minY + notesHeaderHeight / 2 - 6, width: min(64, sidebar.width - 44), height: 12),
            radius: 6,
            style: .fill
        ))
        let rowWidth = sidebar.width - ProgramBoardLayout.panelHorizontalPadding * 2
        for index in 0..<SettingsCategory.allCases.count {
            let row = CGRect(
                x: sidebar.minX + ProgramBoardLayout.panelHorizontalPadding,
                y: sidebar.minY + ProgramBoardLayout.projectListTopOffset
                    + CGFloat(index) * (ProgramBoardLayout.projectRowHeight + ProgramBoardLayout.projectCardSpacing),
                width: rowWidth,
                height: ProgramBoardLayout.projectRowHeight
            )
            guard row.maxY <= sidebar.maxY - 12 else { break }
            let iconMinX = row.minX + ProgramBoardLayout.projectRowHorizontalInset - 4 + 4
            bones.append(SkeletonBone(
                rect: CGRect(x: iconMinX, y: row.midY - 8, width: 16, height: 16),
                radius: 4,
                style: .fill
            ))
            bones.append(SkeletonBone(
                rect: CGRect(x: iconMinX + 16 + 4 + 8, y: row.midY - 5, width: min(120, rowWidth * (index.isMultiple(of: 2) ? 0.55 : 0.42)), height: 10),
                radius: 5,
                style: .fill
            ))
        }

        // The settings: section titles, each over rows of a label and a control.
        let contentMinX = pane.minX + style.detailPadding.leading
        let contentWidth = pane.width - style.detailPadding.leading - style.detailPadding.trailing
        let footerTop = pane.maxY - settingsFooterHeight
        let controlWidth = min(SettingsLayout.controlMaxWidth, contentWidth * 0.4)
        let rowHeight = SharedActionButtonMetrics.controlHeight + SettingsLayout.rowVerticalPadding * 2
        var y = pane.minY + style.detailPadding.top
        sections: for rowCount in [3, 2, 3] {
            let title = CGRect(x: contentMinX, y: y, width: 120, height: 12)
            guard title.maxY + SettingsLayout.sectionTitleSpacing + rowHeight <= footerTop - style.detailPadding.bottom else { break }
            bones.append(SkeletonBone(rect: title, radius: 6, style: .fill))
            y = title.maxY + SettingsLayout.sectionTitleSpacing
            for row in 0..<rowCount {
                guard y + rowHeight <= footerTop - style.detailPadding.bottom else { break sections }
                let midY = y + rowHeight / 2
                bones.append(SkeletonBone(
                    rect: CGRect(x: contentMinX, y: midY - 5, width: min(220, contentWidth * (row.isMultiple(of: 2) ? 0.3 : 0.22)), height: 10),
                    radius: 5,
                    style: .fill
                ))
                bones.append(SkeletonBone(
                    rect: CGRect(
                        x: contentMinX + contentWidth - controlWidth,
                        y: midY - SharedActionButtonMetrics.controlHeight / 2,
                        width: controlWidth,
                        height: SharedActionButtonMetrics.controlHeight
                    ),
                    radius: SharedActionButtonMetrics.cornerRadius,
                    style: .outline
                ))
                y += rowHeight
            }
            y += SettingsLayout.sectionSpacing
        }

        // The footer: the save status's icon and line.
        let footerMidY = footerTop + 1 + style.footerPadding.top + 7
        let footerMinX = pane.minX + style.footerPadding.leading
        bones.append(SkeletonBone(
            rect: CGRect(x: footerMinX, y: footerMidY - 6, width: 12, height: 12),
            radius: 6,
            style: .fill
        ))
        bones.append(SkeletonBone(
            rect: CGRect(x: footerMinX + 24, y: footerMidY - 4, width: min(160, contentWidth * 0.4), height: 8),
            radius: 4,
            style: .fill
        ))

        // Each agent card: the name, the Work style picker, and the orb.
        let inset = SettingsAgentCardLayout.contentInset
        for card in panels.dropFirst(2) {
            let pickerWidth = min(112, card.width - inset * 2)
            let picker = CGRect(x: card.maxX - inset - pickerWidth, y: card.minY + inset, width: pickerWidth, height: SharedActionButtonMetrics.controlHeight)
            bones.append(SkeletonBone(rect: picker, radius: SharedActionButtonMetrics.cornerRadius, style: .outline))
            bones.append(SkeletonBone(
                rect: CGRect(x: card.minX + inset, y: picker.midY - 7, width: max(0, min(72, picker.minX - SettingsAgentCardLayout.contentGap - card.minX - inset)), height: 14),
                radius: 7,
                style: .fill
            ))
            let orb = min(card.width - 24, card.height - ParticleFieldRenderer.orbVerticalReserve) * 0.6
            guard orb > 24 else { continue }
            bones.append(SkeletonBone(
                rect: CGRect(x: card.midX - orb / 2, y: card.midY - orb / 2, width: orb, height: orb),
                radius: orb / 2,
                style: .fill
            ))
        }
        return bones
    }
}

/// How a dot field arrives and leaves: it disintegrates. The dots are dealt
/// into cohorts in a fixed, scattered order across the grid. As presence
/// rises from 0 to 1 each cohort fades in a little after the last, so dots
/// appear here and there across the field until it is full; falling back
/// to 0 runs the same way in reverse, the last dots to arrive leaving first.
enum DotPresence {
    /// Enough cohorts, each fading briefly, that dots visibly arrive one
    /// by one rather than the field fading as a block.
    static let cohorts = 24
    /// The share of the presence sweep each cohort spends fading.
    static let fade: Double = 0.12
    /// The sweep runs longer than an ordinary fade so the scatter reads.
    static let enterDuration: TimeInterval = 0.45
    static let exitDuration: TimeInterval = 0.35
    /// How long content replacing a dot field waits: its exit plus a beat.
    static let replacementDelay: TimeInterval = exitDuration + RelayMotion.replacementGap
    /// The sweep moves at an even pace so cohorts arrive evenly spaced.
    static var enter: Animation { .linear(duration: enterDuration) }
    static var exit: Animation { .linear(duration: exitDuration) }

    /// Deals a dot to a cohort by its grid position: fixed, so a relayout
    /// never reshuffles a field mid-transition, and scattered, so the
    /// cohorts do not form stripes.
    static func cohort(column: Int, row: Int) -> Int {
        // MurmurHash3's finaliser over the two coordinates, so neighbouring
        // dots land in unrelated cohorts.
        var hash = UInt32(truncatingIfNeeded: column) &* 0x9E37_79B1
        hash = hash &+ UInt32(truncatingIfNeeded: row) &* 0x85EB_CA77
        hash ^= hash >> 16
        hash &*= 0x85EB_CA6B
        hash ^= hash >> 13
        hash &*= 0xC2B2_AE35
        hash ^= hash >> 16
        return Int(hash % UInt32(cohorts))
    }

    /// The slice of the sweep, from 0 to 1, over which a cohort fades.
    static func window(ofCohort cohort: Int) -> (start: Double, end: Double) {
        let start = Double(cohort) / Double(cohorts) * (1 - fade)
        return (start, start + fade)
    }

    /// A cohort's opacity at a presence between 0 (gone) and 1 (all there).
    static func opacity(ofCohort cohort: Int, presence: Double) -> Float {
        let window = window(ofCohort: cohort)
        return Float(min(1, max(0, (presence - window.start) / fade)))
    }
}

/// The skeleton loader for SwiftUI screens.
struct SkeletonLoader: NSViewRepresentable {
    let layout: SkeletonLoaderLayout
    let label: String
    @Environment(\.dotPresence) private var presence

    func makeNSView(context: Context) -> SkeletonLoaderView {
        let view = SkeletonLoaderView(layout: layout, label: label)
        view.setPresence(presence)
        return view
    }

    func updateNSView(_ view: SkeletonLoaderView, context: Context) {
        view.setLabel(label)
        view.setPresence(presence)
    }
}

/// The skeleton's layers sit in this view so the panel glass can go under them.
private final class SkeletonOverlayView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
