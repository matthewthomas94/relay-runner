import SwiftUI
import UIKit

/// A small drawing that redraws itself `fps` times a second, for the app's
/// always-on motion (the agent orb, the status glyphs). It draws into its own
/// layer from a display link, outside SwiftUI's update: a `TimelineView` with
/// a `Canvas` re-renders the screen's view graph on every frame, which kept
/// the idle Agents screen at about half a core (RR-560). While `paused`, off
/// screen, or with the app not active it holds its last frame and costs
/// nothing.
struct FrameCanvas: UIViewRepresentable {
    var fps: Int
    var paused = false
    /// Draws one frame at `time` (seconds since the reference date) in a
    /// y-down context `size` points across.
    var draw: (CGContext, CGSize, TimeInterval) -> Void

    func makeUIView(context: Context) -> FrameCanvasView { FrameCanvasView() }

    func updateUIView(_ view: FrameCanvasView, context: Context) {
        view.drawFrame = draw
        view.fps = fps
        view.paused = paused || context.environment.scenePhase != .active
        view.setNeedsDisplay()
    }
}

final class FrameCanvasView: UIView {
    var drawFrame: (CGContext, CGSize, TimeInterval) -> Void = { _, _, _ in }
    var fps = 30 { didSet { if fps != oldValue { updateLink() } } }
    var paused = false { didSet { if paused != oldValue { updateLink() } } }
    private var link: CADisplayLink?

    /// Whether the display link is running.
    var isAnimating: Bool { link != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateLink()
    }

    /// The link runs only while there is something to animate. It retains
    /// this view, so leaving the window has to end it.
    private func updateLink() {
        link?.invalidate()
        link = nil
        guard window != nil, !paused, fps > 0 else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        let rate = Float(fps)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() { setNeedsDisplay() }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        drawFrame(context, bounds.size, Date.timeIntervalSinceReferenceDate)
    }
}
