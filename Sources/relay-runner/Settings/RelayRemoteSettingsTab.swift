import AppKit
import SwiftUI

/// Copy for the Remote Login row, resolved from the banner probe.
struct RelayRemoteLoginPresentation: Equatable {
    let title: String
    let description: String
    let showsSettingsLink: Bool

    /// Said up front on a standard account: only an administrator can turn on Remote Login.
    static let administratorNeeded = "Turning on Remote Login needs an administrator. Ask an administrator of this Mac to turn it on in System Settings › General › Sharing, allowing only your account. Relay Remote uses key authentication only and never your password."

    static func resolve(_ state: RelayRemoteController.RemoteLoginState,
                        isAdministrator: Bool = MacAccount.isAdministrator) -> Self {
        switch state {
        case .checking:
            return Self(title: "Checking Remote Login…", description: "Looking for the Mac's SSH server.", showsSettingsLink: false)
        case .available:
            return Self(
                title: "Remote Login is on",
                description: "Paired devices connect with their own key. Relay Remote uses key authentication only.",
                showsSettingsLink: false
            )
        case .unavailable:
            return Self(
                title: "Remote Login is off",
                description: isAdministrator
                    ? "Turn on Remote Login in System Settings › General › Sharing, allowing only your user. Relay Remote uses key authentication only and never your password."
                    : administratorNeeded,
                showsSettingsLink: true
            )
        }
    }
}

struct RelayRemoteSettingsTab: View {
    @Bindable var controller: RelayRemoteController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SettingsStack {
            SettingsSection("Pair a Device") {
                RelaySwap(controller.phase, alignment: .topLeading) { phase in
                    pairingContent(phase)
                }
                if let errorMessage = controller.errorMessage {
                    Text(errorMessage)
                        .font(AppTypography.font(.settingsDescription))
                        .foregroundStyle(SettingsSurfaceColor.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, SettingsLayout.rowVerticalPadding)
                        .transition(.relayText)
                }
            }

            SettingsSection("Paired Devices") {
                if controller.devices.isEmpty {
                    SettingsRow {
                        Text("No paired devices")
                            .font(AppTypography.font(.settingsDescription))
                            .foregroundStyle(SettingsSurfaceColor.secondaryText)
                    }
                    .transition(.relayElement)
                }
                ForEach(controller.devices) { device in
                    deviceRow(device)
                        .transition(.relayElement)
                }
            }

            SettingsSection("Remote Login") {
                RelaySwap(controller.remoteLogin, style: .text, alignment: .leading) { state in
                    remoteLoginRow(RelayRemoteLoginPresentation.resolve(state))
                }
            }

            SettingsSection("Tailscale") {
                RelaySwap(controller.tailscale.state, style: .text, alignment: .leading) { state in
                    tailscaleRow(TailscalePresentation.resolve(state))
                }
                ForEach(TailscalePresentation.repairHints(state: controller.tailscale.state, devices: controller.devices, magicDNSName: controller.tailscale.magicDNSName), id: \.self) { hint in
                    SettingsRow {
                        Text(hint)
                            .font(AppTypography.font(.settingsDescription))
                            .foregroundStyle(SettingsSurfaceColor.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .transition(.relayElement)
                }
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: controller.devices)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: controller.errorMessage)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: controller.tailscale.install)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: controller.tailscale.state)
        .task { await controller.refresh() }
        .task { await controller.tailscale.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await controller.tailscale.refresh() }
        }
    }

    private func tailscaleRow(_ presentation: TailscalePresentation) -> some View {
        let setup = controller.tailscale
        return SettingsRow {
            VStack(alignment: .leading, spacing: 10) {
                SettingsRowLabel(presentation.title, description: presentation.description)
                if presentation.buttons.contains(.install), let line = Self.installLine(setup.install) {
                    Text(line.text)
                        .font(AppTypography.font(.settingsDescription))
                        .foregroundStyle(line.isError ? SettingsSurfaceColor.error : SettingsSurfaceColor.secondaryText)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.relayText)
                }
                if let error = setup.loginItemError, presentation.buttons.contains(.startAtLogin) {
                    Text(error)
                        .font(AppTypography.font(.settingsDescription))
                        .foregroundStyle(SettingsSurfaceColor.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.relayText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: SettingsLayout.labelControlSpacing)
            if !presentation.buttons.isEmpty {
                HStack(spacing: 8) {
                    ForEach(presentation.buttons, id: \.self) { button in
                        tailscaleButton(button)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func tailscaleButton(_ button: TailscalePresentation.Button) -> some View {
        let setup = controller.tailscale
        switch button {
        case .install:
            SettingsActionButton(
                title: "Install Tailscale",
                icon: .download,
                prominence: .primary,
                isEnabled: !Self.isInstalling(setup.install)
            ) {
                Task { await setup.installTailscale() }
            }
        case .downloadPage:
            SettingsActionButton(title: "Download from Tailscale", icon: .squareArrowOutUpRight) {
                NSWorkspace.shared.open(TailscaleSetup.downloadPageURL)
            }
        case .open:
            SettingsActionButton(title: "Open Tailscale", icon: .squareArrowOutUpRight, prominence: .primary) {
                setup.openTailscale()
            }
        case .startAtLogin:
            SettingsActionButton(title: "Start at Login", icon: .power, prominence: .primary) {
                Task { await setup.startAtLogin() }
            }
        case .openLoginItems:
            SettingsActionButton(title: "Open Login Items", icon: .squareArrowOutUpRight) {
                NSWorkspace.shared.open(TailscaleSetup.loginItemsSettingsURL)
            }
        case .checkAgain:
            SettingsActionButton(title: "Check Again", icon: .refreshCw) {
                Task { await setup.refresh() }
            }
        }
    }

    static func isInstalling(_ status: TailscaleSetup.InstallStatus) -> Bool {
        switch status {
        case .downloading, .verifying: return true
        case .idle, .opened, .failed: return false
        }
    }

    static func installLine(_ status: TailscaleSetup.InstallStatus) -> (text: String, isError: Bool)? {
        switch status {
        case .idle:
            return nil
        case .downloading(let fraction):
            guard let fraction else { return ("Downloading Tailscale…", false) }
            return ("Downloading Tailscale… \(Int((fraction * 100).rounded()))%", false)
        case .verifying:
            return ("Checking that the package is signed by Tailscale…", false)
        case .opened:
            return ("Tailscale's installer is open. Finish it, allow the network extension, then sign in.", false)
        case .failed(let message):
            return (message, true)
        }
    }

    private func remoteLoginRow(_ presentation: RelayRemoteLoginPresentation) -> some View {
        SettingsRow {
            SettingsRowLabel(presentation.title, description: presentation.description)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: SettingsLayout.labelControlSpacing)
            if presentation.showsSettingsLink {
                HStack(spacing: 8) {
                    SettingsActionButton(title: "Open Sharing Settings", icon: .squareArrowOutUpRight) {
                        NSWorkspace.shared.open(RemoteLoginProbe.systemSettingsURL)
                    }
                    SettingsActionButton(title: "Check Again", icon: .refreshCw) {
                        Task { await controller.refresh() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func pairingContent(_ phase: RelayRemoteController.Phase) -> some View {
        switch phase {
        case .idle:
            SettingsControlRow("Pair an iPhone", description: "Shows a one-time code to scan with Relay Remote. It expires after ten minutes.") {
                SettingsActionButton(
                    title: "Pair a Device",
                    icon: .qrCode,
                    prominence: .primary,
                    isEnabled: controller.remoteLogin == .available
                ) {
                    controller.beginPairing()
                }
            }
        case .starting:
            SettingsRow {
                SettingsRowLabel("Preparing a pairing code…")
            }
        case .showingCode(let code):
            pairingCodeCard(code)
        case .confirming(let request):
            confirmationCard(request)
        case .finished(let outcome):
            SettingsControlRow(Self.outcomeTitle(outcome)) {
                SettingsActionButton(title: "Done", icon: .check) {
                    controller.dismissOutcome()
                }
            }
        }
    }

    private func pairingCodeCard(_ code: RelayRemoteController.PairingCode) -> some View {
        SettingsRow {
            HStack(alignment: .top, spacing: 18) {
                Image(decorative: code.image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 168, height: 168)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityLabel("Pairing code")

                VStack(alignment: .leading, spacing: 10) {
                    SettingsRowLabel(
                        "Scan with Relay Remote",
                        description: "Open Relay Remote on your iPhone and scan this code. It works once and only on this screen."
                    )
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(Self.countdown(until: code.expiresAt, now: context.date))
                            .font(AppTypography.monospacedFont(size: 11))
                            .foregroundStyle(SettingsSurfaceColor.secondaryText)
                            .monospacedDigit()
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        SettingsActionButton(title: "Cancel", icon: .x) {
                            controller.cancelPairing()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The confirmation sheet: nothing is trusted until the user allows it here.
    private func confirmationCard(_ request: RelayRemotePairingRequest) -> some View {
        SettingsRow {
            VStack(alignment: .leading, spacing: 12) {
                SettingsRowLabel(
                    "Allow \u{201C}\(request.deviceName)\u{201D}?",
                    description: "Check that this fingerprint matches the one Relay Remote shows on the iPhone."
                )
                Text(request.fingerprint)
                    .font(AppTypography.monospacedFont(size: 11))
                    .foregroundStyle(SettingsSurfaceColor.primaryText)
                    .textSelection(.enabled)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(SettingsSurfaceColor.rowFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Toggle("Only from my home network and Tailscale", isOn: $controller.restrictToNetwork)
                    .font(AppTypography.font(.settingsDescription))
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    SettingsActionButton(title: "Deny", icon: .x) {
                        controller.decide(allow: false)
                    }
                    SettingsActionButton(title: "Allow", icon: .check, prominence: .primary) {
                        controller.decide(allow: true)
                    }
                }
            }
        }
    }

    private func deviceRow(_ device: RelayRemoteController.Device) -> some View {
        SettingsControlRow(
            device.name,
            description: device.restrictedToNetwork
                ? "\(device.fingerprint) · home network and Tailscale only"
                : device.fingerprint
        ) {
            SettingsActionButton(title: "Unpair", icon: .circleMinus) {
                controller.unpair(device)
            }
        }
    }

    static func outcomeTitle(_ outcome: RelayRemotePairingOutcome) -> String {
        switch outcome {
        case .paired(let name): return "\(name) is paired"
        case .denied: return "Pairing declined"
        case .expired: return "The pairing code expired"
        case .cancelled: return "Pairing cancelled"
        case .failed(let message): return "Pairing failed. \(message)"
        }
    }

    static func countdown(until expiry: Date, now: Date) -> String {
        let remaining = max(0, Int(expiry.timeIntervalSince(now).rounded(.up)))
        return String(format: "Expires in %d:%02d", remaining / 60, remaining % 60)
    }
}
