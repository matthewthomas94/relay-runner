import AppIntents

/// RR-557: "Talk to Relay" in the Shortcuts app, under the Action button's
/// Shortcut option, and for Siri and Back Tap.
struct RelayRemoteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkToRelayIntent(),
                    phrases: ["Talk to \(.applicationName)", "Start talking in \(.applicationName)"],
                    shortTitle: "Talk to Relay",
                    systemImageName: "mic.fill")
    }
}
