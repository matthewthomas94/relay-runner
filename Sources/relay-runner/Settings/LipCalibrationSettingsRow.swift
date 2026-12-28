import SwiftUI

/// RR-665: the calibration's row in the TrueWhisper section: what is recorded,
/// the training and its result, which has no page of its own.
struct LipCalibrationSettingsRow: View {
    let calibration: LipCalibration
    let model: LipReadingModelInstall
    let permission: TrueWhisperCameraPermission
    let onCalibrate: () -> Void
    @State private var isConfirmingDeletion = false

    private var isModelDownloading: Bool {
        if case .downloading = model.download.state { return true }
        return false
    }

    private var presentation: LipCalibrationRowPresentation {
        LipCalibrationRowPresentation(
            state: calibration.state, total: calibration.sentences.count, outcome: calibration.outcome,
            camera: permission.camera, isModelInstalled: model.isInstalled,
            isModelDownloading: isModelDownloading, deletionFailed: calibration.deletionFailed)
    }

    var body: some View {
        LipCalibrationRow(
            presentation: isConfirmingDeletion ? nil : presentation, progress: calibration.trainingProgress, act: act)
            .onAppear { calibration.refresh() }
    }

    private func act(_ action: LipCalibrationRow.Action) {
        switch action {
        case .record: onCalibrate()
        case .retryTraining: calibration.retryTraining()
        case .allowCamera: permission.requestCameraPrompt { _ in }
        case .openSystemSettings: permission.openSettings(for: .camera)
        case .askToDelete: isConfirmingDeletion = true
        case .keep: isConfirmingDeletion = false
        case .delete:
            isConfirmingDeletion = false
            calibration.delete()
        }
    }
}

/// The row for a presentation, or the question before deleting for none.
struct LipCalibrationRow: View {
    enum Action { case record, retryTraining, allowCamera, openSystemSettings, askToDelete, keep, delete }

    let presentation: LipCalibrationRowPresentation?
    let progress: Double
    let act: (Action) -> Void

    var body: some View {
        // The design's row: the controls as wide as they are, level with the
        // middle of the text, which gets all the rest.
        HStack(spacing: GraphicalTheme.spaceS) {
            SettingsRowLabel(
                presentation == nil ? "Delete your calibration?" : "Lip calibration",
                description: presentation?.description
                    ?? "This removes its pictures and your personal lip reader from this Mac.")
                .frame(maxWidth: .infinity, alignment: .leading)
            RelaySwap(presentation?.controls, alignment: .trailing) { controls in
                HStack(spacing: GraphicalTheme.spaceXS) {
                    if let controls {
                        if controls.canDelete {
                            SettingsActionButton(
                                title: "Delete", icon: .trash, prominence: .icon,
                                accessibilityLabel: "Delete the lip calibration",
                                helpText: "Delete calibration"
                            ) { act(.askToDelete) }
                        }
                        control(controls.main)
                    } else {
                        // Offered equal shares, the wider one would cut its title.
                        Group {
                            SettingsActionButton(title: "Cancel", icon: nil) { act(.keep) }
                            SettingsActionButton(
                                title: "Delete", icon: .trash, accessibilityLabel: "Delete the lip calibration"
                            ) { act(.delete) }
                        }
                        .fixedSize()
                    }
                }
            }
            .fixedSize()
        }
        .padding(.vertical, SettingsLayout.rowVerticalPadding)
        .frame(minHeight: 60)
    }

    @ViewBuilder
    private func control(_ control: LipCalibrationRowPresentation.Control) -> some View {
        switch control {
        case .none:
            EmptyView()
        case .calibrate:
            SettingsActionButton(title: "Calibrate", icon: .video) { act(.record) }
        case .carryOn:
            SettingsActionButton(
                title: "Carry on", icon: .video, accessibilityLabel: "Carry on with the lip calibration"
            ) { act(.record) }
        case .calibrateAgain:
            SettingsActionButton(title: "Calibrate again", icon: .refreshCw) { act(.record) }
        case .waiting:
            Text("Waiting")
                .font(AppTypography.font(.settingsDescription))
                .foregroundStyle(SettingsSurfaceColor.mutedText)
        case .progress:
            ProgressView(value: progress)
                .progressViewStyle(.graphical)
                .frame(width: 130)
                .accessibilityLabel("Lip reader training")
        case .retryTraining:
            SettingsActionButton(
                title: "Try again", icon: .refreshCw, accessibilityLabel: "Try the training again"
            ) { act(.retryTraining) }
        case .allowCamera:
            SettingsActionButton(title: "Allow camera", icon: .video) { act(.allowCamera) }
        case .openSystemSettings:
            SettingsActionButton(title: "Open System Settings", icon: .externalLink) { act(.openSystemSettings) }
        }
    }
}

/// What the row says and offers.
struct LipCalibrationRowPresentation: Equatable {
    enum Control: Hashable {
        case none, calibrate, carryOn, calibrateAgain, waiting, progress, retryTraining, allowCamera, openSystemSettings
    }

    struct Controls: Hashable {
        var main: Control
        /// There is something to delete, and nothing that is at work on it.
        var canDelete: Bool
    }

    var description: String
    var controls: Controls

    init(
        state: LipCalibration.State, total: Int, outcome: LipCalibration.Outcome?, camera: PermissionStatus,
        isModelInstalled: Bool, isModelDownloading: Bool, deletionFailed: Bool = false
    ) {
        // Everything that records needs the camera.
        let recording = { (control: Control) -> Control in
            switch camera {
            case .granted: return control
            case .notDetermined: return .allowCamera
            case .denied, .restricted: return .openSystemSettings
            }
        }
        let cameraNote = "Relay Runner can't use the camera."
        let result = outcome.map { Self.result($0, isModelInstalled: isModelInstalled) }
        var needsCamera = false
        switch state {
        case .unknown:
            description = "Makes lip reading more accurate for you."
            controls = Controls(main: .none, canDelete: false)
        case .unavailable:
            description = "The lip-reading service is missing. Reinstall Relay Runner."
            controls = Controls(main: .none, canDelete: false)
        case .notCalibrated:
            needsCamera = camera != .granted
            description = needsCamera
                ? "" : "Mouth \(total) short sentences to make lip reading more accurate for you."
            controls = Controls(main: recording(.calibrate), canDelete: false)
        case .partlyRecorded(let recorded):
            needsCamera = camera != .granted
            // The reader of the round before stays in use until this one is done.
            description = result.map { "\($0) \(recorded) of \(total) sentences recorded again." }
                ?? "\(recorded) of \(total) sentences recorded."
            controls = Controls(main: recording(.carryOn), canDelete: true)
        case .waitingForModel:
            description = "All \(total) recorded. " + (isModelDownloading
                ? "Training starts once the lip-reading model has downloaded."
                : "Training starts once you choose Lip reading or Both and its model has downloaded.")
            controls = Controls(main: .waiting, canDelete: true)
        case .waitingForLipReading:
            description = "All \(total) recorded. Training starts a few minutes after you last used lip reading."
            controls = Controls(main: .waiting, canDelete: true)
        case .training:
            description = "Training your lip reader in the background."
            controls = Controls(main: .progress, canDelete: false)
        case .trainingFailed:
            description = "The training failed. Your sentences are kept."
            controls = Controls(main: .retryTraining, canDelete: true)
        case .calibrated:
            needsCamera = camera != .granted
            description = result ?? ""
            controls = Controls(main: recording(.calibrateAgain), canDelete: true)
        }
        if needsCamera { description = description.isEmpty ? cameraNote : "\(description) \(cameraNote)" }
        if deletionFailed { description = "The calibration couldn't be deleted. \(description)" }
    }

    /// How many words in a hundred each reader got wrong, on sentences that
    /// were not practised.
    static func result(_ outcome: LipCalibration.Outcome, isModelInstalled: Bool) -> String {
        guard outcome.helped else { return "It didn't read you any better, so lip reading stays as it was." }
        let before = LipCalibration.Outcome.inHundred(outcome.standardErrors, of: outcome.words)
        let after = LipCalibration.Outcome.inHundred(outcome.personalErrors, of: outcome.words)
        if !isModelInstalled {
            return "Turns on with the lip-reading model. Gets \(after) words in 100 wrong, down from \(before)."
        }
        return outcome.isOn
            ? "On. Gets \(after) words in 100 wrong, down from \(before)."
            : "Off, because it was made for another lip-reading model. Calibrate again to turn it on."
    }
}
