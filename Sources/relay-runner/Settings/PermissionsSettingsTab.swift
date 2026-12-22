import SwiftUI

enum PermissionActionIntent: Equatable {
    case requestSetup(PermissionKind)
}

/// Flat list of every component the app depends on, with a live status
/// indicator and an action button where one makes sense. Designed to be the
/// single place a user (or support request) can look to answer "what's
/// wrong with my install?" without digging through logs.
struct PermissionsSettingsTab: View {
    static let privacyPermissionOrder: [PermissionKind] = [
        .microphone,
        .accessibility,
        .screenRecording,
    ]
    static let onboardingSectionTitle = "Onboarding"
    static let onboardingRowTitle = RelayPermissionReset.rowTitle
    static let onboardingRowDescription = RelayPermissionReset.rowDescription
    static let onboardingActionTitle = RelayPermissionReset.buttonTitle

    @Bindable var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The confirmation before the permissions are reset.
    @State private var confirmsPermissionReset = false
    @State private var servicesPresent: Bool = false
    @State private var bridgeAlive: Bool = false
    /// Nudged every 1s so we re-read state that isn't observable on its own
    /// (the permission grants). Faster cadence keeps the tab feeling live
    /// when the user is actively flipping toggles in System Settings.
    @State private var refreshTrigger = UUID()
    /// RR-622: the Runtime checks start processes (`launchctl`, and `pgrep`
    /// whenever no bridge is running), so they run off the main thread, one
    /// at a time, and no more often than `runtimeCheckInterval`.
    @State private var runtimeCheckInFlight = false
    @State private var lastRuntimeCheck = Date.distantPast
    static let runtimeCheckInterval: TimeInterval = 3

    private let refreshTimer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    var body: some View {
        SettingsStack {
            SettingsSection(Self.onboardingSectionTitle) {
                SettingsControlRow(
                    Self.onboardingRowTitle,
                    description: Self.onboardingRowDescription
                ) {
                    SettingsActionButton(
                        title: Self.onboardingActionTitle,
                        icon: .refreshCw
                    ) {
                        confirmsPermissionReset = true
                    }
                }
                .graphicalAlert(
                    RelayPermissionReset.confirmTitle,
                    isPresented: $confirmsPermissionReset,
                    message: RelayPermissionReset.confirmMessage + "\n\n" + RelayPermissionReset.keptNote,
                    actions: [
                        GraphicalDialogAction("Cancel", role: .cancel) {},
                        GraphicalDialogAction(RelayPermissionReset.confirmAction, role: .destructive) {
                            RelayPermissionReset.perform(appState: appState)
                        },
                    ]
                )
            }

            if !Self.visibleResetPermissions(appState.permissions.resetSinceLastRun).isEmpty {
                SettingsSection {
                    SettingsRow {
                        staleGrantBanner
                    }
                }
                .transition(.relayElement)
            }

            SettingsSection("Privacy Permissions") {
                ForEach(Array(Self.privacyPermissionOrder.enumerated()), id: \.element) { index, kind in
                    if index > 0 {
                        SettingsDivider()
                    }
                    permissionRow(kind)
                }
            }

            SettingsSection("Runtime") {
                voiceServicesRow
                SettingsDivider()
                sttModelRow
                SettingsDivider()
                voiceBridgeRow
            }
        }
        .animation(
            RelayMotion.change(reduceMotion: reduceMotion),
            value: Self.visibleResetPermissions(appState.permissions.resetSinceLastRun)
        )
        .onAppear { refresh() }
        .onReceive(refreshTimer) { _ in refresh() }
    }

    // MARK: - Stale-grant banner

    /// One-time notice shown when permissions that were granted on a
    /// previous run appear denied now. Dismissable; also clears
    /// automatically when the user re-grants.
    @ViewBuilder
    private var staleGrantBanner: some View {
        let names = Self.visibleResetPermissions(appState.permissions.resetSinceLastRun)
            .map(\.displayName)
            .joined(separator: ", ")
        HStack(alignment: .top, spacing: 10) {
            LucideImage(.rotateCcw, size: 20)
                .foregroundStyle(SettingsSurfaceColor.neutralAccent)
            VStack(alignment: .leading, spacing: 4) {
                Text("Permissions were reset")
                    .font(AppTypography.font(.cardHeading))
                RelaySwap(names, style: .text, alignment: .leading) { names in
                    Text("\(names) showed as granted on a previous run but appear denied now. macOS sometimes resets permissions after an OS update or app reinstall — re-grant below to continue using the affected features.")
                        .font(AppTypography.font(.settingsDescription))
                        .foregroundStyle(SettingsSurfaceColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            SettingsActionButton(
                title: "Dismiss",
                icon: .x,
                prominence: .secondary
            ) {
                for kind in appState.permissions.resetSinceLastRun {
                    appState.permissions.acknowledgeReset(kind)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Rows

    private func permissionRow(_ kind: PermissionKind) -> some View {
        let status = appState.permissions.status(for: kind)
        let restricted = appState.permissions.likelyRestricted.contains(kind)
        return statusRow(
            label: kind.displayName,
            state: permissionState(status: status, restricted: restricted),
            detail: Self.permissionDetailText(
                kind: kind,
                status: status,
                restricted: restricted
            ),
            action: permissionAction(kind: kind, status: status)
        )
    }

    private var voiceServicesRow: some View {
        statusRow(
            label: "Voice model & services",
            state: servicesPresent ? .ok : .idle,
            detail: servicesPresent
                ? "Speech model, skills and orchestrator installed"
                : "Not yet installed — will be installed on first session",
            action: nil
        )
    }

    private var sttModelRow: some View {
        let readiness = appState.setupRuntimeReadiness
        return statusRow(
            label: "Speech-to-Text model",
            state: Self.sttRowState(for: readiness),
            detail: readiness.statusDetail,
            action: readiness.canRetry ?
                RowAction(title: "Retry Setup", icon: .refreshCw) { appState.retrySTTSetup() }
                : nil
        )
    }

    private static func sttRowState(for readiness: SetupRuntimeReadiness) -> RowState {
        switch readiness {
        case .notStarted:
            return .idle
        case .preparing:
            return .loading
        case .ready:
            return .ok
        case .failed:
            return .error
        }
    }

    private var voiceBridgeRow: some View {
        statusRow(
            label: "Voice bridge",
            state: bridgeAlive ? .ok : .idle,
            detail: bridgeAlive
                ? "Running — voice session active"
                : "Not running — start a session to launch",
            action: nil
        )
    }

    // MARK: - Row builder

    private enum RowState {
        case ok, error, loading, idle, locked
    }

    private struct RowAction {
        let title: String
        let icon: LucideIcon?
        let perform: () -> Void
    }

    private func statusRow(label: String,
                           state: RowState,
                           detail: String,
                           action: RowAction?) -> some View {
        SettingsRow {
            RelaySwap(state) { state in
                stateIcon(state)
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                RelaySwap(detail, style: .text, alignment: .leading) { detail in
                    Text(detail)
                        .font(AppTypography.font(.settingsDescription))
                        .foregroundStyle(SettingsSurfaceColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if let action {
                SettingsActionButton(
                    title: action.title,
                    icon: action.icon,
                    prominence: .secondary,
                    action: action.perform
                )
                .transition(.relayElement)
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: action?.title)
    }

    @ViewBuilder
    private func stateIcon(_ state: RowState) -> some View {
        switch state {
        case .ok:
            LucideImage(.circleCheck, size: 16).foregroundStyle(SettingsSurfaceColor.mutedText)
        case .error:
            LucideImage(.octagonX, size: 16).foregroundStyle(SettingsSurfaceColor.error)
        case .loading:
            ProgressView().controlSize(.small)
        case .idle:
            LucideImage(.circle, size: 16).foregroundStyle(SettingsSurfaceColor.mutedText)
        case .locked:
            LucideImage(.lock, size: 16).foregroundStyle(SettingsSurfaceColor.error)
        }
    }

    // MARK: - Permission helpers

    private func permissionState(status: PermissionStatus, restricted: Bool) -> RowState {
        if restricted { return .locked }
        switch status {
        case .granted:       return .ok
        case .denied:        return .error
        case .restricted:    return .locked
        case .notDetermined: return .idle
        }
    }

    static func permissionDetailText(kind: PermissionKind,
                                     status: PermissionStatus,
                                     restricted: Bool) -> String {
        if restricted {
            return "Blocked by a device policy — contact your IT admin."
        }
        switch status {
        case .granted:       return "Granted"
        case .denied where kind == .microphone:
            return "Denied — click Ask Again to show Apple's microphone prompt."
        case .denied where kind == .accessibility:
            return "Denied — Relay Actions click, type, key, scroll, and UI automation are disabled until restored."
        case .denied where kind == .screenRecording:
            return "Denied — Relay Vision screenshots are disabled until restored in System Settings."
        case .denied:        return "Denied — open System Settings to allow."
        case .notDetermined where kind == .accessibility:
            return "Not set up — grant to enable Relay Actions click, type, key, scroll, and UI automation."
        case .notDetermined where kind == .screenRecording:
            return "Not set up — grant to enable Relay Vision screenshots."
        case .notDetermined: return "Not yet requested."
        case .restricted:    return "Restricted by system policy."
        }
    }

    private func permissionAction(kind: PermissionKind,
                                  status: PermissionStatus) -> RowAction? {
        guard let title = Self.permissionActionTitle(kind: kind, status: status) else { return nil }
        if kind == .microphone {
            return RowAction(title: title, icon: .mic) {
                appState.requestPermissionSetup(
                    kind,
                    source: .settingsPermissions,
                    purpose: Self.permissionDetailText(kind: kind, status: status, restricted: false)
                )
            }
        }
        return RowAction(title: title, icon: .settings) {
            appState.requestPermissionSetup(
                kind,
                source: .settingsPermissions,
                purpose: Self.permissionDetailText(kind: kind, status: status, restricted: false)
            )
        }
    }

    static func permissionActionTitle(kind: PermissionKind,
                                      status: PermissionStatus) -> String? {
        guard status != .granted else { return nil }
        if kind == .microphone {
            return status == .denied ? "Ask Again" : "Request"
        }
        return "Open Settings"
    }

    static func visibleResetPermissions(_ resetPermissions: Set<PermissionKind>) -> [PermissionKind] {
        privacyPermissionOrder.filter(resetPermissions.contains)
    }

    static func permissionActionIntent(kind: PermissionKind,
                                       status: PermissionStatus) -> PermissionActionIntent? {
        guard status != .granted else { return nil }
        return .requestSetup(kind)
    }

    // MARK: - Refresh

    private func refresh() {
        refreshTrigger = UUID()
        let now = Date()
        guard Self.runtimeCheckIsDue(
            inFlight: runtimeCheckInFlight,
            lastCheck: lastRuntimeCheck,
            now: now
        ) else { return }
        runtimeCheckInFlight = true
        lastRuntimeCheck = now
        // RR-565: the install check runs `launchctl` and a health request, so
        // it stays off the main thread. RR-622: so does the bridge check.
        let processManager = appState.processManager
        DispatchQueue.global(qos: .userInitiated).async {
            let installed = Self.servicesInstalled()
            let alive = processManager.bridgeAlive()
            DispatchQueue.main.async {
                servicesPresent = installed
                bridgeAlive = alive
                runtimeCheckInFlight = false
            }
        }
    }

    static func runtimeCheckIsDue(inFlight: Bool, lastCheck: Date, now: Date) -> Bool {
        !inFlight && now.timeIntervalSince(lastCheck) >= runtimeCheckInterval
    }

    private static func servicesInstalled() -> Bool {
        // Defer to RelaySetupInstaller.alreadyInstalled — it's the single source
        // of truth for "is the install fully done": the Kokoro speech-model
        // files, the skills and the orchestrator. If any is missing, the
        // relay-bridge bash side will run the install, so the Settings row
        // should reflect that the install isn't really done.
        RelaySetupInstaller.alreadyInstalled
    }
}
