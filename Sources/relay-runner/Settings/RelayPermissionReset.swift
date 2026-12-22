import AppKit

/// Settings › Permissions: turns off Relay Runner's privacy permissions and
/// reopens it into onboarding, so the permission steps can be tried again
/// without losing notes, tickets, projects or settings (user, 2026-12-21).
/// It replaces Reset Relay Runner, which removed everything.
enum RelayPermissionReset {
    static let rowTitle = "Redo onboarding from scratch"
    static let rowDescription =
        "Turns off Relay Runner’s permissions, then restarts it into onboarding. Your notes, tickets and settings stay."
    static let buttonTitle = "Reset Permissions\u{2026}"
    static let confirmTitle = "Reset permissions and redo onboarding?"
    static let confirmMessage =
        "Relay Runner turns off its microphone, control, input monitoring and screen recording access, then reopens into onboarding so you can grant them again."
    static let keptNote = "Kept: notes, tickets, projects, settings, sign-ins and models."
    static let confirmAction = "Reset and Reopen"

    /// `tccutil` clears every privacy grant for one app; for its own app it
    /// needs no administrator.
    static func tccutilArguments(bundleIdentifier: String) -> [String] {
        ["reset", "All", bundleIdentifier]
    }

    /// Marks onboarding to start again at its permission steps on the next
    /// launch, as Redo onboarding does, without touching anything else.
    static func queueOnboardingRedo(flagURLs: OnboardingFlagURLs = .live) {
        OnboardingResumeState.clear()
        try? Data().write(to: flagURLs.started)
        try? Data().write(to: flagURLs.manualRedo)
    }

    /// Clears the grants, then quits and reopens: a running app keeps the
    /// grants it already checked until it restarts.
    @MainActor
    static func perform(appState: AppState?,
                        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
                        relaunchGuard: PermissionRelaunchGuard = PermissionRelaunchGuard()) {
        queueOnboardingRedo()
        if let bundleIdentifier {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = tccutilArguments(bundleIdentifier: bundleIdentifier)
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                NSLog("[RelayRunner] Permission reset failed: %@", error.localizedDescription)
            }
        }
        appState?.prepareForSparkleRelaunch()
        relaunchGuard.arm(reason: "permission reset")
        NSApp.terminate(nil)
    }
}
