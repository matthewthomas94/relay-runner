import AppIntents
import SwiftUI
import WidgetKit

/// RR-557: the "Talk" control. It runs `TalkToRelayIntent`, which opens the
/// app and starts or stops talking, and shows the microphone on while the
/// phone is talking. The app reloads it on every start and stop.
struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: TalkControlState.kind, provider: TalkingProvider()) { talking in
            ControlWidgetButton(action: TalkToRelayIntent()) {
                Label(talking ? "Listening" : "Talk", systemImage: talking ? "mic.fill" : "mic")
            }
            .tint(.orange)
        }
        .displayName("Talk")
        .description("Talk to your Action Button Agent in Relay Remote. Press again to send.")
    }
}

/// Whether the phone is talking, as the app last recorded it.
struct TalkingProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        TalkControlState.isTalking
    }
}
