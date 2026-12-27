import SwiftUI
import UIKit

/// RR-602: a swipe in from a screen edge moves one tab along, in the tab
/// bar's order. In from the right edge moves one tab right (Agents to
/// Workspace, then Notetaker, then Settings); in from the left edge one tab left.
/// The pages and the tab bar's pill follow the finger, and letting go
/// before halfway, unless flung, puts them back.
enum TabEdgeSwipe {
    /// How much of the finger's speed at release counts towards how far it
    /// went, so a short quick flick still turns the page.
    static let flingProjection: Double = 0.2

    /// The tab a swipe in from `edge` moves to from `tab`, or nil at the end
    /// of the row (nothing left of Agents, nothing right of Settings).
    static func target(from tab: MainTab, edge: HorizontalEdge) -> MainTab? {
        let tabs = MainTab.allCases
        guard let index = tabs.firstIndex(of: tab) else { return nil }
        let next = edge == .trailing ? index + 1 : index - 1
        return tabs.indices.contains(next) ? tabs[next] : nil
    }

    /// How far the swipe is to the next tab, 0 to 1: the finger's distance
    /// in from `edge`, as a share of the screen's `width`.
    static func progress(translation: Double, width: Double, edge: HorizontalEdge) -> Double {
        guard width > 0 else { return 0 }
        return min(max(inward(translation, edge) / width, 0), 1)
    }

    /// Where the pages and the pill sit, in tabs from the selected one:
    /// positive towards the right, negative towards the left.
    static func shift(translation: Double, width: Double, edge: HorizontalEdge) -> Double {
        let progress = progress(translation: translation, width: width, edge: edge)
        return edge == .trailing ? progress : -progress
    }

    /// Whether letting go moves to the next tab: past halfway once the
    /// finger's speed is projected on, so a fling commits early and a flick
    /// back cancels late.
    static func commits(translation: Double, velocity: Double, width: Double, edge: HorizontalEdge) -> Bool {
        guard width > 0 else { return false }
        let projected = inward(translation, edge) + inward(velocity, edge) * flingProjection
        return projected / width >= 0.5
    }

    /// A horizontal amount measured inwards from `edge`: leftwards from the
    /// right edge, rightwards from the left edge.
    private static func inward(_ value: Double, _ edge: HorizontalEdge) -> Double {
        edge == .trailing ? -value : value
    }
}

/// The finger of a tab edge swipe, as `MainTabView` follows it.
enum TabEdgeSwipePhase: Equatable {
    /// The finger has moved `translation` points horizontally, on a screen `width` wide.
    case changed(translation: Double, width: Double)
    /// The finger has let go, moving at `velocity` points a second.
    case ended(translation: Double, velocity: Double, width: Double)
    /// The system took the touch away.
    case cancelled
}

/// A swipe in from the left or right screen edge (`UIScreenEdgePanGestureRecognizer`),
/// for the tab edge swipe. It only starts at the screen's very edge, so the
/// in-tab gestures keep the rest of the screen:
/// - a horizontal scroller (the agent strip, the project tabs) under the
///   edge waits for it to fail, so the two never move together, and scrolls
///   as before from anywhere else;
/// - a system back swipe (another screen edge recogniser, as a pushed view's)
///   goes first;
/// - touches on text being edited or selected are left to the text.
/// `isEnabled` false (a modal up) turns it off.
struct TabEdgeSwipeGesture: UIGestureRecognizerRepresentable {
    let edge: HorizontalEdge
    var isEnabled = true
    /// Whether a swipe from this edge can start now (there is a tab that way).
    let canBegin: () -> Bool
    let onPhase: (TabEdgeSwipePhase) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let recognizer = UIScreenEdgePanGestureRecognizer()
        recognizer.edges = edge == .leading ? .left : .right
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
        context.coordinator.canBegin = canBegin
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        let view = recognizer.view
        let width = Double(view?.bounds.width ?? 0)
        let translation = Double(recognizer.translation(in: view).x)
        switch recognizer.state {
        case .began, .changed:
            onPhase(.changed(translation: translation, width: width))
        case .ended:
            onPhase(.ended(translation: translation, velocity: Double(recognizer.velocity(in: view).x), width: width))
        case .cancelled, .failed:
            onPhase(.cancelled)
        default:
            break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(canBegin: canBegin)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var canBegin: () -> Bool

        init(canBegin: @escaping () -> Bool) {
            self.canBegin = canBegin
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            canBegin()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            !(touch.view is UITextInput)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            other is UIScreenEdgePanGestureRecognizer && !(other.delegate is Coordinator)
        }
    }
}
