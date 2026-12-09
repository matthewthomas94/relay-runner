import AppKit

final class RelayRunnerAppDelegate: NSObject, NSApplicationDelegate {
    var handlesDockReopenWithSettings = true
    var settingsOpener: () -> Void = {
        SettingsPresenter.open()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        RelayMetricKitSubscriber.shared.start()
        RelayDiagnostics.shared.record(
            process: "app",
            phase: "app_launch",
            outcome: "ready"
        )
        DispatchQueue.global(qos: .utility).async {
            RelayRemoteLaunch.prepare()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        RelayDiagnostics.shared.record(
            process: "app",
            phase: "app_launch",
            outcome: "stopped"
        )
        // RR-622: events are written in the background; the last ones must
        // reach the journal before the process goes.
        RelayDiagnostics.shared.flush()
        // An open pairing code must not outlive the app; expiry-time is the backstop.
        try? RelayRemoteEnvironment.live.authorizedKeys.removeAllPairingLines()
        RelayMetricKitSubscriber.shared.stop()
    }

    /// RR-564: closing the Workspace window, the last one open, only hides
    /// it. Relay Runner keeps running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        return handleDockReopen(activationPolicy: sender.activationPolicy())
    }

    func handleDockReopen(activationPolicy: NSApplication.ActivationPolicy) -> Bool {
        guard handlesDockReopenWithSettings else { return true }
        guard activationPolicy == .regular else { return true }

        settingsOpener()
        return false
    }
}
