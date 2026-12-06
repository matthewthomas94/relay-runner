import AppKit
import SwiftUI

/// RR-618: Settings › General's Reset Relay Runner. It removes everything
/// Relay Runner has written for this user, so the next launch is a first
/// install, and keeps the Claude and Codex CLIs and their sign-ins.
///
/// The app stops its sessions and services and unregisters the power helper,
/// then hands the reset to `relay-rs fresh-install --reset-profile all`,
/// which runs once the app has quit: a running app would otherwise write its
/// settings and onboarding progress back as they were removed.
enum RelayRunnerReset {
    static let title = "Reset Relay Runner"
    static let buttonTitle = "Reset\u{2026}"
    static let rowDescription =
        "Removes everything Relay Runner has stored on this Mac, so it opens like a new install."
    static let confirmTitle = "Reset and Quit"
    static let sheetMessage =
        "Relay Runner quits, then removes what it has stored for you. Next time you open it, setup starts from the welcome screen."
    static let removed = [
        "Settings, onboarding progress, projects list, notes and run history",
        "Voice and speech recognition models",
        "Relay skills and tools in Claude and Codex",
        "Relay Remote paired devices",
        "Background services, caches and permissions",
    ]
    static let kept = [
        "Your Claude and Codex sign-ins and apps",
        "Your projects' folders and files",
    ]
    static let removeAppTitle = "Also move Relay Runner to the Trash"

    static func removeAppNote(needsAdministrator: Bool) -> String {
        needsAdministrator
            ? "Moving it out of this folder asks for an administrator password. Nothing else does."
            : "No administrator password is needed."
    }

    /// Moving the app needs an administrator only when this account can't
    /// write to the folder that holds it.
    static func needsAdministrator(toRemove bundle: URL = Bundle.main.bundleURL) -> Bool {
        !FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path)
    }

    /// The job that runs the reset once the app has quit. It copies relay-rs
    /// out of the bundle, so the app itself can go to the Trash first. The
    /// folder's name avoids the process markers the reset refuses to run beside.
    struct Job {
        let directory: URL
        let script: URL
        let log: URL

        static func prepare(bundle: URL = Bundle.main.bundleURL,
                            temporary: URL = FileManager.default.temporaryDirectory) throws -> Job {
            let relayRS = bundle.appendingPathComponent("Contents/MacOS/relay-rs")
            guard FileManager.default.isExecutableFile(atPath: relayRS.path) else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: relayRS.path])
            }
            let directory = temporary.appendingPathComponent("rr-reset-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: relayRS, to: directory.appendingPathComponent("relay-rs"))
            let script = directory.appendingPathComponent("reset.sh")
            try Data(scriptText.utf8).write(to: script)
            return Job(directory: directory, script: script, log: temporary.appendingPathComponent("rr-reset.log"))
        }

        /// Waits for the app to exit, runs the reset, and says so if it
        /// couldn't finish. The log stays in the account's temporary folder.
        static let scriptText = """
        #!/bin/bash
        # Relay Runner reset (RR-618): runs once the app has quit.
        trap '' HUP
        pid="$1"; log="$2"; dir="$(cd "$(dirname "$0")" && pwd)"
        for _ in $(seq 1 600); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        if "$dir/relay-rs" fresh-install --reset-profile all --execute \\
            --confirm-daemon-stopped --confirm-profile all >"$log" 2>&1; then
            rm -rf "$dir"
        else
            /usr/bin/osascript -e 'on run argv' \\
                -e 'display alert "Relay Runner couldn’t finish resetting" message ("Quit anything still using it, then run the reset again from Terminal. Details are in " & item 1 of argv) as warning' \\
                -e 'end run' "$log" >/dev/null 2>&1
        fi

        """

        func start(appPID: Int32 = ProcessInfo.processInfo.processIdentifier) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [script.path, String(appPID), log.path]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }
    }

    /// Confirmed: stop everything, unregister the power helper, start the
    /// reset job, optionally move the app to the Trash, and quit.
    @MainActor
    static func perform(appState: AppState?, removeApp: Bool) {
        let bundle = Bundle.main.bundleURL
        let job: Job
        do {
            job = try Job.prepare(bundle: bundle)
        } catch {
            showFailure("Relay Runner couldn’t prepare the reset: \(error.localizedDescription)")
            return
        }
        // Sessions, the voice bridge, the orchestrator and the bundled helpers,
        // as before an update relaunch.
        appState?.prepareForSparkleRelaunch()
        KeepAwakeHelperRegistration.live().unregister()
        do {
            try job.start()
        } catch {
            try? FileManager.default.removeItem(at: job.directory)
            showFailure("Relay Runner couldn’t start the reset: \(error.localizedDescription)")
            return
        }
        if removeApp, bundle.pathExtension == "app" {
            moveToTrash(bundle)
        }
        NSApp.terminate(nil)
    }

    /// The Trash without a password where this account may move the app,
    /// otherwise through the standard administrator prompt.
    private static func moveToTrash(_ bundle: URL) {
        if (try? FileManager.default.trashItem(at: bundle, resultingItemURL: nil)) != nil { return }
        let stamp = Int(Date().timeIntervalSince1970)
        let target = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash/\(bundle.deletingPathExtension().lastPathComponent) \(stamp).app")
        let quoted = { (path: String) in
            "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let source = "do shell script \"/bin/mv \" & quoted form of \(quoted(bundle.path)) & \" \" & "
            + "quoted form of \(quoted(target.path)) with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
    }

    @MainActor
    private static func showFailure(_ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }
}

/// RR-618: the confirmation's state. Each request starts with the app kept.
struct RelayRunnerResetConfirmation: Equatable {
    var isPresented = false
    var removeApp = false

    mutating func request() {
        removeApp = false
        isPresented = true
    }

    mutating func cancel() {
        isPresented = false
    }
}

/// RR-618: what the confirmation lists, and the remove-app choice.
struct RelayRunnerResetSheetContent: View {
    @Binding var removeApp: Bool
    let needsAdministrator: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: GraphicalTheme.spaceS) {
            list("Removed", RelayRunnerReset.removed)
            list("Kept", RelayRunnerReset.kept)
            Toggle(RelayRunnerReset.removeAppTitle, isOn: $removeApp)
                .font(AppTypography.font(.body))
                .foregroundStyle(GraphicalTheme.neutral10)
            Text(RelayRunnerReset.removeAppNote(needsAdministrator: needsAdministrator))
                .font(AppTypography.font(.body))
                .foregroundStyle(GraphicalTheme.neutral7)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func list(_ heading: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(heading)
                .font(AppTypography.font(.body))
                .foregroundStyle(GraphicalTheme.neutral10)
            ForEach(items, id: \.self) { item in
                Text("\u{2022} \(item)")
                    .font(AppTypography.font(.body))
                    .foregroundStyle(GraphicalTheme.neutral7)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
