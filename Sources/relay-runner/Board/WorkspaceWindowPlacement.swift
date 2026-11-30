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

/// The detached frame the user last left the Workspace at.
struct WorkspaceWindowFrameStore {
    static let defaultsKey = "WorkspaceWindowFrame"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> CGRect? {
        guard let string = defaults.string(forKey: Self.defaultsKey) else { return nil }
        let frame = NSRectFromString(string)
        guard frame.width > 0, frame.height > 0 else { return nil }
        return frame
    }

    func save(_ frame: CGRect) {
        guard frame.width > 0, frame.height > 0 else { return }
        defaults.set(NSStringFromRect(frame), forKey: Self.defaultsKey)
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
