import SwiftUI
import WidgetKit

/// RR-557: Relay Remote's controls for Control Center, the Lock Screen and
/// the Action button.
@main
struct RelayRemoteControlsBundle: WidgetBundle {
    var body: some Widget {
        TalkControl()
    }
}
