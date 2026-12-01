import AppKit
import CoreGraphics

/// RR-586: what a toggle does with a visible Workspace. A detached window
/// that is covered, minimised or on another Space comes to the front instead
/// of docking into the notch; only an exposed one docks and closes.
enum WorkspaceToggleExposure {
    enum Action: Equatable {
        case raise
        case dock
    }

    /// One on-screen window from `CGWindowListCopyWindowInfo`, in the list's
    /// front-to-back order, with bounds in the top-left-origin display space.
    struct ListedWindow: Equatable {
        var number: Int
        var ownerPID: Int32
        var layer: Int
        var alpha: Double
        var bounds: CGRect
    }

    /// Windows from other apps at or above this layer (Dock, menu bar,
    /// status items, screen-saver overlays) never count as covering.
    static let coveringLayerLimit = 20
    /// A window covers the Workspace once it hides at least this share of it.
    static let coveredShare: CGFloat = 0.1

    static func action(
        isDetached: Bool,
        isMiniaturized: Bool,
        isOnActiveSpace: Bool,
        isFullScreen: Bool,
        appIsActive: Bool,
        panelIsKeyOrMain: Bool,
        panelNumber: Int,
        panelBounds: CGRect,
        ownPID: Int32,
        windows: [ListedWindow]
    ) -> Action {
        guard isDetached else { return .dock }
        if isMiniaturized || !isOnActiveSpace || isFullScreen { return .raise }
        if appIsActive, panelIsKeyOrMain { return .dock }
        // Not in the on-screen list at all: hidden, or on another Space.
        guard let panelIndex = windows.firstIndex(where: { $0.number == panelNumber }) else {
            return .raise
        }
        let panelArea = panelBounds.width * panelBounds.height
        guard panelArea > 0 else { return .dock }
        let covered = windows[..<panelIndex].contains { window in
            guard window.ownerPID != ownPID,
                  window.layer >= 0, window.layer < coveringLayerLimit,
                  window.alpha > 0 else { return false }
            let overlap = window.bounds.intersection(panelBounds)
            guard !overlap.isNull else { return false }
            return overlap.width * overlap.height >= panelArea * coveredShare
        }
        return covered ? .raise : .dock
    }

    /// The current on-screen windows, front to back.
    static func onScreenWindows() -> [ListedWindow] {
        guard let info = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else { return [] }
        return info.compactMap { entry in
            guard let number = entry[kCGWindowNumber as String] as? Int,
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict)
            else { return nil }
            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1
            return ListedWindow(number: number, ownerPID: pid, layer: layer, alpha: alpha, bounds: bounds)
        }
    }

    /// `frame` (bottom-left origin) in the window list's top-left space.
    static func listBounds(forFrame frame: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? frame.maxY
        return CGRect(
            x: frame.minX,
            y: primaryHeight - frame.maxY,
            width: frame.width,
            height: frame.height
        )
    }
}
