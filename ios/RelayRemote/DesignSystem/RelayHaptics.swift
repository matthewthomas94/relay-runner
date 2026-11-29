import UIKit

/// Haptics fired straight from a touch handler. SwiftUI's `sensoryFeedback`
/// only plays when it sees its trigger change between renders, so a quick tap
/// that presses and releases within one frame can go silent; these play on
/// every call. The generators are prepared ahead so the first tap is not late.
@MainActor
enum RelayHaptics {
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let notification = UINotificationFeedbackGenerator()

    /// A finger landing on a primary control.
    static func press() {
        medium.impactOccurred()
        medium.prepare()
    }

    /// A finger landing on any other pressable control (`relayPressed`).
    static func tap() {
        light.impactOccurred()
        light.prepare()
    }

    /// The finger lifting.
    static func release() {
        light.impactOccurred()
        light.prepare()
    }

    /// RR-557: an action that could not start, such as talking with the Mac unreachable.
    static func failure() {
        notification.notificationOccurred(.error)
        notification.prepare()
    }

    static func prepare() {
        medium.prepare()
        light.prepare()
        notification.prepare()
    }
}
