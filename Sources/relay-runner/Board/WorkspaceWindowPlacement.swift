import AppKit

/// RR-564: where the Workspace sits as a window. It reveals docked under the
/// notch, then drops into a normal window, and docks back to close.
enum WorkspaceWindowPlacement {
    /// The gap the window keeps below the menu bar when it first detaches.
    static let detachGap: CGFloat = 8
    static let minimumSize = CGSize(width: 900, height: 520)
    /// A remembered frame is usable while this much of its top bar lies on
    /// some display, so the user can still grab it.
    static let minimumVisibleTopBar = CGSize(width: 120, height: 24)
    static let topBarHeight: CGFloat = BoardSurfaceLayout.navigationTopPadding + BoardSurfaceLayout.navigationHeight

    /// The docked surface: the screen's full width, hanging from its top edge.
    static func dockedFrame(screenFrame: CGRect, surfaceHeight: CGFloat) -> CGRect {
        CGRect(
            x: screenFrame.minX,
            y: screenFrame.maxY - surfaceHeight,
            width: screenFrame.width,
            height: surfaceHeight
        )
    }

    /// The first detached frame: the docked surface's size, dropped just
    /// below the menu bar and notch, and kept inside the visible frame.
    static func firstPlacement(docked: CGRect, visibleFrame: CGRect) -> CGRect {
        let top = min(docked.maxY, visibleFrame.maxY - detachGap)
        let height = max(0, min(docked.height, top - visibleFrame.minY))
        let width = min(docked.width, visibleFrame.width)
        let x = min(max(docked.minX, visibleFrame.minX), visibleFrame.maxX - width)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

    /// The remembered frame while it can still be reached, else `fallback`.
    static func restoredFrame(saved: CGRect?, visibleFrames: [CGRect], fallback: CGRect) -> CGRect {
        guard let saved, isReachable(saved, visibleFrames: visibleFrames) else { return fallback }
        return saved
    }

    static func isReachable(_ frame: CGRect, visibleFrames: [CGRect]) -> Bool {
        guard frame.width > 0, frame.height > 0 else { return false }
        let topBar = CGRect(
            x: frame.minX,
            y: frame.maxY - min(topBarHeight, frame.height),
            width: frame.width,
            height: min(topBarHeight, frame.height)
        )
        return visibleFrames.contains { visible in
            let overlap = topBar.intersection(visible)
            return !overlap.isNull
                && overlap.width >= minimumVisibleTopBar.width
                && overlap.height >= minimumVisibleTopBar.height
        }
    }

    /// The display the Workspace docks back to: the built-in display, with
    /// its notch, when one is attached, else the main (menu bar) display.
    static func dockScreenIndex(builtInFlags: [Bool]) -> Int? {
        guard !builtInFlags.isEmpty else { return nil }
        return builtInFlags.firstIndex(of: true) ?? 0
    }

    static func dockScreen(_ screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        dockScreenIndex(builtInFlags: screens.map(\.isBuiltIn)).map { screens[$0] }
    }

    /// The index of the first of `screenFrames` that holds `point`.
    static func screenIndex(containing point: CGPoint, in screenFrames: [CGRect]) -> Int? {
        screenFrames.firstIndex { $0.contains(point) }
    }

    /// The display a close flies back to: the one under the pointer when the
    /// close starts, else the one the window is on, else `dockScreenIndex`.
    static func closeScreenIndex(pointerIndex: Int?, windowIndex: Int?, builtInFlags: [Bool]) -> Int? {
        pointerIndex ?? windowIndex ?? dockScreenIndex(builtInFlags: builtInFlags)
    }

    /// `closeScreenIndex` for the attached displays.
    static func closeScreen(
        pointer: CGPoint,
        windowScreen: NSScreen?,
        screens: [NSScreen] = NSScreen.screens
    ) -> NSScreen? {
        closeScreenIndex(
            pointerIndex: screenIndex(containing: pointer, in: screens.map(\.frame)),
            windowIndex: windowScreen.flatMap { window in screens.firstIndex { $0 == window } },
            builtInFlags: screens.map(\.isBuiltIn)
        ).map { screens[$0] }
    }
}

/// How a request to close the Workspace plays out.
enum WorkspaceCloseTrigger: Equatable {
    /// Double tap Shift, the wheel, a voice or remote toggle, or any hide.
    case toggle
    /// The red window button.
    case closeButton
    /// Command-W outside a Terminal tab that consumes it.
    case closeShortcut
}

enum WorkspaceCloseRoute: Equatable {
    /// Fly back under the notch, then play the close into it.
    case dockAndAnimate
    /// Hide straight away, as any Mac app closes a window.
    case hideImmediately

    static func resolve(_ trigger: WorkspaceCloseTrigger) -> WorkspaceCloseRoute {
        switch trigger {
        case .toggle: return .dockAndAnimate
        case .closeButton, .closeShortcut: return .hideImmediately
        }
    }
}

/// What the window must undo before it can fly back to the notch.
enum WorkspaceDockPreparation: Equatable {
    case none
    case deminiaturize
    case exitFullScreen

    static func resolve(isMiniaturized: Bool, isFullScreen: Bool) -> WorkspaceDockPreparation {
        if isMiniaturized { return .deminiaturize }
        if isFullScreen { return .exitFullScreen }
        return .none
    }
}

extension NSScreen {
    var isBuiltIn: Bool {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return false
        }
        return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
    }
}

/// One stage of a Workspace motion that runs as several stages on a single
/// curve: out of the notch, across, down and out into the window when it
/// opens; the reverse when it closes. Each stage covers a share of the
/// curve's progress in proportion to how far it travels, so the speed
/// carries across from one stage to the next and the stages read as one
/// movement with no stop between them.
struct WorkspaceMotionStage {
    let curve: RelayMotion.Curve
    let totalDuration: TimeInterval
    /// The share of the curve's progress this stage covers.
    let progressRange: ClosedRange<CGFloat>
    /// The share of the motion's time it takes, found from `progressRange`.
    let timeRange: ClosedRange<CGFloat>

    init(curve: RelayMotion.Curve, totalDuration: TimeInterval, progress: ClosedRange<CGFloat>) {
        self.curve = curve
        self.totalDuration = totalDuration
        progressRange = progress
        timeRange = Self.time(at: progress.lowerBound, curve: curve)...Self.time(at: progress.upperBound, curve: curve)
    }

    var duration: TimeInterval {
        totalDuration * Double(timeRange.upperBound - timeRange.lowerBound)
    }

    /// The stage's own progress, 0 to 1, at `fraction` of its duration.
    func progress(_ fraction: CGFloat) -> CGFloat {
        let t = min(max(fraction, 0), 1)
        let span = progressRange.upperBound - progressRange.lowerBound
        guard span > 0 else { return t }
        let time = timeRange.lowerBound + (timeRange.upperBound - timeRange.lowerBound) * t
        return min(max((curve.progress(time) - progressRange.lowerBound) / span, 0), 1)
    }

    /// The time at which `curve` reaches `progress`.
    private static func time(at progress: CGFloat, curve: RelayMotion.Curve) -> CGFloat {
        guard progress > 0 else { return 0 }
        guard progress < 1 else { return 1 }
        var lower: CGFloat = 0
        var upper: CGFloat = 1
        for _ in 0..<24 {
            let middle = (lower + upper) / 2
            if curve.progress(middle) < progress { lower = middle } else { upper = middle }
        }
        return (lower + upper) / 2
    }
}

/// The Workspace's open and close as single motions. Opening eases out as it
/// leaves the notch: it widens, drops and settles into the window. Closing
/// eases in: the window rises to the notch, the surface lifts and narrows,
/// and it speeds into the notch. The progress shares follow how far each
/// stage travels on a laptop display: about as far across as down, and a
/// short hop between the docked surface and the window.
enum WorkspaceMotion {
    static let openCurve = RelayMotion.Curve(x1: 0.33, y1: 1, x2: 0.68, y2: 1)
    static let openDuration: TimeInterval = 0.65 * RelayMotion.durationScale
    static let closeCurve = RelayMotion.Curve(x1: 0.32, y1: 0, x2: 0.67, y2: 0)
    static let closeDuration: TimeInterval = 0.65 * RelayMotion.durationScale

    static let openWiden = WorkspaceMotionStage(curve: openCurve, totalDuration: openDuration, progress: 0...0.45)
    static let openDrop = WorkspaceMotionStage(curve: openCurve, totalDuration: openDuration, progress: 0.45...0.97)
    static let openFlight = WorkspaceMotionStage(curve: openCurve, totalDuration: openDuration, progress: 0.97...1)

    static let closeFlight = WorkspaceMotionStage(curve: closeCurve, totalDuration: closeDuration, progress: 0...0.03)
    static let closeLift = WorkspaceMotionStage(curve: closeCurve, totalDuration: closeDuration, progress: 0.03...0.55)
    static let closeNarrow = WorkspaceMotionStage(curve: closeCurve, totalDuration: closeDuration, progress: 0.55...1)
}
