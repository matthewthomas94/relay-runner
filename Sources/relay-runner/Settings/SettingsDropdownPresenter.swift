import AppKit
import SwiftUI

/// A child panel keeps dropdowns above scrolling Settings content without native popover chrome.
struct SettingsDropdownPresenter<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    /// The panel is at least this wide; by default it matches the anchor.
    var minWidth: CGFloat = 0
    /// Align the panel's right edge with the anchor's, for controls at a trailing edge.
    var alignsTrailing = false
    @ViewBuilder let content: Content

    init(isPresented: Binding<Bool>, minWidth: CGFloat = 0, alignsTrailing: Bool = false,
         @ViewBuilder content: () -> Content) {
        self._isPresented = isPresented
        self.minWidth = minWidth
        self.alignsTrailing = alignsTrailing
        self.content = content()
    }

    func makeNSView(context: Context) -> SettingsDropdownAnchorView { SettingsDropdownAnchorView() }

    func updateNSView(_ view: SettingsDropdownAnchorView, context: Context) {
        view.minWidth = minWidth
        view.alignsTrailing = alignsTrailing
        if isPresented {
            view.present(AnyView(content)) { isPresented = false }
        } else {
            view.hide()
        }
    }

    /// The trigger can leave while its menu is open, as the Terminal tab's
    /// Start button does once an agent starts; the menu still eases out.
    static func dismantleNSView(_ view: SettingsDropdownAnchorView, coordinator: ()) {
        view.hide()
    }
}

final class SettingsDropdownAnchorView: NSView, NSWindowDelegate {
    /// Room around the menu for its shadow, which the panel draws itself:
    /// the system window shadow outlines a borderless panel with a hard rim.
    static let shadowInset: CGFloat = 16

    private var panel: SettingsDropdownPanel?
    /// True while the panel eases out; presenting again reverses it in place.
    private var isClosing = false
    private var eventMonitor: Any?
    private var onDismiss: (() -> Void)?
    var minWidth: CGFloat = 0
    var alignsTrailing = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A menu already easing out finishes its exit; it goes with the window otherwise.
        if window == nil, !isClosing { hide(animated: false) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if !isClosing { positionPanel() }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        if !isClosing { positionPanel() }
    }

    func present(_ content: AnyView, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        let menu = AnyView(content.padding(Self.shadowInset))
        if let panel, let hosting = panel.contentView as? NSHostingView<AnyView> {
            hosting.rootView = menu
            guard isClosing else {
                positionPanel()
                return
            }
            // Reopened mid-exit: the same panel turns around from where it is.
            isClosing = false
            panel.ignoresMouseEvents = false
            panel.delegate = self
            positionPanel()
            if panel.parent == nil { window?.addChildWindow(panel, ordered: .above) }
            RelayWindowMotion.present(panel, origin: growthOrigin)
            installEventMonitor()
            return
        }
        guard let window else { return }
        let hosting = NSHostingView(rootView: menu)
        let panel = SettingsDropdownPanel(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.animationBehavior = .none
        panel.level = window.level
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.contentView = hosting
        panel.delegate = self
        self.panel = panel
        positionPanel()
        window.addChildWindow(panel, ordered: .above)
        RelayWindowMotion.present(panel, origin: growthOrigin)
        installEventMonitor()
    }

    private func installEventMonitor() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            guard let self, let panel = self.panel, !self.isClosing else { return event }
            if event.window === panel {
                // The shadow's margin belongs to the panel but not to the menu.
                let menu = panel.contentView?.bounds.insetBy(dx: Self.shadowInset, dy: Self.shadowInset) ?? .zero
                if event.type == .scrollWheel || menu.contains(event.locationInWindow) { return event }
                self.dismiss()
                return event
            }
            // A second click on the field closes it instead of closing and immediately reopening it.
            let clickedField = event.type != .scrollWheel && event.window === self.window
                && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
            self.dismiss()
            return clickedField ? nil : event
        }
    }

    /// The menu's rect on screen, under or over the anchor, inside the screen.
    private func menuFrame(fitting: NSSize, anchor: NSRect) -> (frame: NSRect, opensUpward: Bool) {
        let size = NSSize(width: max(anchor.width, minWidth, fitting.width), height: fitting.height)
        let gap: CGFloat = 8
        var origin = NSPoint(x: alignsTrailing ? anchor.maxX - size.width : anchor.minX,
                             y: anchor.minY - gap - size.height)
        var opensUpward = false
        if let visible = window?.screen?.visibleFrame, visible.intersects(anchor) {
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            if origin.y < visible.minY {
                origin.y = anchor.maxY + gap
                opensUpward = true
            }
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        }
        return (NSRect(origin: origin, size: size), opensUpward)
    }

    /// Where the menu grows from: the edge that faces the trigger, under the trigger's centre.
    private var growthOrigin = UnitPoint.top

    private func positionPanel() {
        guard let panel, let window, let hosting = panel.contentView else { return }
        let anchor = window.convertToScreen(convert(bounds, to: nil))
        let inset = Self.shadowInset
        // Wide content would otherwise stretch the panel past a trailing anchor.
        let fitting = hosting.fittingSize
        let (menu, opensUpward) = menuFrame(
            fitting: NSSize(width: fitting.width - inset * 2, height: fitting.height - inset * 2), anchor: anchor
        )
        let frame = menu.insetBy(dx: -inset, dy: -inset)
        let x = min(max((anchor.midX - frame.minX) / frame.width, 0), 1)
        // UnitPoint runs top-down.
        growthOrigin = UnitPoint(x: x, y: opensUpward ? 1 - inset / frame.height : inset / frame.height)
        panel.setFrame(frame, display: true)
    }

    func windowDidResignKey(_ notification: Notification) {
        if !isClosing { dismiss() }
    }

    private func dismiss() {
        let callback = onDismiss
        hide()
        callback?()
    }

    func hide(animated: Bool = true) {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        onDismiss = nil
        guard let panel, !(animated && isClosing) else { return }
        panel.delegate = nil
        panel.ignoresMouseEvents = true
        if panel.isKeyWindow { window?.makeKey() }
        let close = { [weak self] in
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            if let self, self.panel === panel {
                self.panel = nil
                self.isClosing = false
            }
        }
        if animated {
            isClosing = true
            RelayWindowMotion.dismiss(panel, origin: growthOrigin, completion: close)
        } else {
            close()
            self.panel = nil
            isClosing = false
        }
    }
}

private final class SettingsDropdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
