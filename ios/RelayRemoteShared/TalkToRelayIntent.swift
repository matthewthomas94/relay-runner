import AppIntents
import Foundation
import WidgetKit

/// RR-557: "Talk to Relay", run by the Action button, the Talk control in
/// Control Center and on the Lock Screen, the App Shortcut, Siri and Back Tap.
/// Not talking, it opens Relay Remote and starts talking to the Action Button
/// Agent (`TriggerAgentPreference`); talking, it stops and sends, as the second
/// tap does in Toggle talk mode. It always brings the app to the foreground
/// first: the phone never records in the background. The file is in both the
/// app and the Controls extension, so the control can name the intent, but
/// `perform` only runs in the app.
struct TalkToRelayIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Relay"
    static let description = IntentDescription(
        "Opens Relay Remote and starts talking to your Action Button Agent, or stops and sends if you are talking.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        TalkActionInbox.shared.press()
        return .result()
    }
}

/// RR-557: hands each press of the action to the app. A press can arrive
/// before the app model is ready on a cold launch; it waits here and runs
/// once the app registers its handler, in order, so a quick second press
/// still stops and sends.
@MainActor
final class TalkActionInbox {
    static let shared = TalkActionInbox()

    private var handler: (() -> Void)?
    private var waiting = 0

    func press() {
        if let handler { handler() } else { waiting += 1 }
    }

    func setHandler(_ handler: @escaping () -> Void) {
        self.handler = handler
        let presses = waiting
        waiting = 0
        for _ in 0..<presses { handler() }
    }
}

/// RR-557: whether the phone is talking, shared with the Controls extension
/// through the App Group so the Talk control shows the microphone on or off.
enum TalkControlState {
    static let kind = "com.relayrunner.remote.talk"
    static let appGroup = "group.com.relayrunner.remote"
    static let talkingKey = "talkControl.isTalking"

    /// The App Group's defaults; the app's own when the group is unavailable.
    static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    static var isTalking: Bool { defaults.bool(forKey: talkingKey) }

    /// Records the state and asks the system to redraw the control.
    static func setTalking(_ talking: Bool) {
        let changed = defaults.object(forKey: talkingKey) == nil || isTalking != talking
        defaults.set(talking, forKey: talkingKey)
        if changed { ControlCenter.shared.reloadControls(ofKind: kind) }
    }
}
