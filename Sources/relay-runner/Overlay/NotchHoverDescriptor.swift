import SwiftUI

/// Hovered controls name themselves in the notch instead of in a tooltip
/// beside the pointer. A descriptor is one to three words: longer copy is
/// not shown at all, so the notch never fills with a sentence. It names the
/// control and never its keyboard shortcut.
enum NotchHoverDescriptor {
    static let maximumWords = 3
    static let delay: TimeInterval = 0.35

    /// Installed by the app once the notch controller exists.
    @MainActor static var presenter: ((String?) -> Void)?
    /// Hovered controls, outermost first: a row, then a button inside it.
    @MainActor private static var shown: [(owner: UUID, label: String)] = []
    /// RR-622: how long the hint stays up after the pointer leaves the last
    /// hovered control. Reaching a neighbouring control inside that time
    /// changes the text in place; the hint used to shrink away and grow again.
    @MainActor static var handoffGrace: TimeInterval = 0.2
    @MainActor private static var pendingCollapse: DispatchWorkItem?
    /// A hint is on screen, the grace after the pointer left included.
    @MainActor static var isPresenting: Bool { !shown.isEmpty || pendingCollapse != nil }

    /// Collapses whitespace. Returns nil for empty copy or more than three words.
    static func normalized(_ text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty, words.count <= maximumWords else { return nil }
        return words.joined(separator: " ")
    }

    static func isValid(_ text: String) -> Bool {
        normalized(text) != nil
    }

    @MainActor static func show(_ text: String, owner: UUID) {
        guard let label = normalized(text) else {
            hide(owner: owner)
            return
        }
        if let index = shown.firstIndex(where: { $0.owner == owner }) {
            // Copy changing in place (a toggle) keeps its depth.
            shown[index].label = label
        } else {
            shown.append((owner, label))
        }
        pendingCollapse?.cancel()
        pendingCollapse = nil
        presenter?(shown.last?.label)
    }

    /// Leaving a control reveals the one it sat inside, if any, so a row's
    /// descriptor returns after the pointer leaves a button on that row.
    @MainActor static func hide(owner: UUID) {
        guard let index = shown.firstIndex(where: { $0.owner == owner }) else { return }
        shown.remove(at: index)
        guard shown.isEmpty, handoffGrace > 0 else {
            presenter?(shown.last?.label)
            return
        }
        // Nothing is hovered now: keep the hint for a moment in case the
        // pointer is on its way to the control next door.
        pendingCollapse?.cancel()
        let collapse = DispatchWorkItem {
            pendingCollapse = nil
            if shown.isEmpty { presenter?(nil) }
        }
        pendingCollapse = collapse
        DispatchQueue.main.asyncAfter(deadline: .now() + handoffGrace, execute: collapse)
    }
}

private struct NotchHintModifier: ViewModifier {
    let text: String
    @State private var owner = UUID()
    @State private var pending: DispatchWorkItem?
    @State private var isShowing = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                pending?.cancel()
                pending = nil
                guard hovering, !text.isEmpty else {
                    hide()
                    return
                }
                let show = DispatchWorkItem {
                    isShowing = true
                    NotchHoverDescriptor.show(text, owner: owner)
                }
                // RR-622: with a hint already up, the next control's copy
                // takes its place at once instead of after the hover delay.
                guard !NotchHoverDescriptor.isPresenting else {
                    show.perform()
                    return
                }
                pending = show
                DispatchQueue.main.asyncAfter(deadline: .now() + NotchHoverDescriptor.delay, execute: show)
            }
            // A control whose copy changes while hovered (a toggle, a slider) updates in place.
            .onChange(of: text) { _, newText in
                guard isShowing else { return }
                NotchHoverDescriptor.show(newText, owner: owner)
            }
            .onDisappear {
                pending?.cancel()
                pending = nil
                hide()
            }
            .accessibilityHint(text)
    }

    private func hide() {
        guard isShowing else { return }
        isShowing = false
        NotchHoverDescriptor.hide(owner: owner)
    }
}

extension View {
    /// Names this control in the notch while hovered. One to three words.
    func notchHint(_ text: String) -> some View {
        modifier(NotchHintModifier(text: text))
    }
}
