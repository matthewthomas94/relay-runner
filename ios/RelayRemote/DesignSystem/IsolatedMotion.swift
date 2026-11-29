import SwiftUI
import UIKit

/// Hosts `content` in a SwiftUI view graph of its own, for motion that has to
/// stay in SwiftUI and redraws on every frame (the Border Beam's shader
/// layers). A `TimelineView` re-renders the view graph it lives in on each
/// frame; in the app's own graph that walked the whole Agents screen, chat
/// included, for every frame of a beam (RR-560). Here only this small graph
/// updates. `content` gets none of the surrounding environment, so hand it
/// what it needs as values. It fills the space it is offered and takes no
/// touches.
struct IsolatedMotion<Content: View>: UIViewRepresentable {
    @ViewBuilder var content: Content

    func makeCoordinator() -> UIHostingController<Content> {
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        return host
    }

    func makeUIView(context: Context) -> UIView { context.coordinator.view }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.rootView = content
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
