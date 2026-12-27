import RelayRemoteKit
import SwiftUI

/// What the Notetaker dock shows: the recorder's state, or a sample's.
struct NotetakerDockState: Equatable {
    var phase = NoteRecorder.Phase.idle
    var seconds = 0
    var notice: NoteRecorder.Notice?
    /// Debug only: Cancel already asks "Confirm?".
    var startsArmed = false

    /// The line above the buttons; none at rest.
    var title: String? {
        switch phase {
        case .idle: return notice?.text
        case .recording: return "Recording"
        case .paused(.user): return "Paused"
        case .paused(.interrupted): return "Paused by another app"
        case .paused(.stopped): return "Recording stopped"
        case .recovered: return "Unsaved recording"
        }
    }

    /// 0:07, 12:04 or 1:02:09.
    var time: String { Self.clock(seconds) }

    static func clock(_ seconds: Int) -> String {
        let (hours, minutes) = (seconds / 3600, seconds / 60 % 60)
        let end = String(format: "%02d", seconds % 60)
        return hours > 0 ? "\(hours):" + String(format: "%02d", minutes) + ":" + end : "\(minutes):" + end
    }

    /// Changes when the dock changes height or buttons.
    var layoutKey: String { "\(title != nil) \(phase == .idle)" }
}

struct NotetakerDockActions {
    var start: () -> Void = {}
    var pause: () -> Void = {}
    var resume: () -> Void = {}
    var save: () -> Void = {}
    var cancel: () -> Void = {}
    var openSettings: () -> Void = {}
}

/// RR-671: the Notetaker tab's panel above the tab bar (screens 30 and 30b):
/// Start Notetaker at rest; while a note is recorded its time, and Cancel,
/// Pause and Save. `MainTabView` draws its surface (`HostedPanel`), as it does
/// the Agents dock's.
struct NotetakerDock: View {
    let state: NotetakerDockState
    var actions = NotetakerDockActions()
    /// False when `MainTabView` draws the panel's surface.
    var drawsGlass = true

    private static let time = RelayTextStyle(weight: .regular, size: 18, lineHeight: 24)
    private static let titleHeight: CGFloat = 38

    /// The room the dock takes at the bottom of the list, as `ProjectTabStrip.reserved`.
    static func reserved(_ state: NotetakerDockState) -> CGFloat {
        RelayMetrics.controlHeight + 2 * AgentDock.padding + ProjectTabStrip.bottomGap + 24
            + (state.title == nil ? 0 : titleHeight + 8)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AgentDock.cornerRadius, style: .continuous)
        VStack(spacing: 8) {
            if let title = state.title {
                header(title).transition(.relayDockSwap)
            }
            // Start gives way to the three buttons, and back.
            ZStack {
                if state.phase == .idle {
                    startButton.transition(.relayDockSwap)
                } else {
                    recordingButtons.transition(.relayDockSwap)
                }
            }
        }
        .padding(AgentDock.padding)
        .background {
            if drawsGlass { RelayGlassBackground(glass: .panel, shape: shape) }
        }
        .clipShape(shape)
        .animation(RelayMotion.dockSwap, value: state.layoutKey)
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                Text(title)
                    .relayTextStyle(.cardTitle).foregroundStyle(RelayColor.neutral10)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .id(title)
                    .transition(.relayDockSwap)
            }
            .animation(RelayMotion.dockSwap, value: title)
            .frame(maxWidth: .infinity, alignment: .leading)
            if state.phase != .idle {
                Text(state.time)
                    .relayTextStyle(Self.time).foregroundStyle(RelayColor.neutral7)
                    .monospacedDigit()
                    .accessibilityLabel(Duration.seconds(state.seconds).formatted(.units(width: .wide)))
            }
        }
        .padding(.horizontal, 6)
        .frame(height: Self.titleHeight)
    }

    @ViewBuilder
    private var startButton: some View {
        let isOff = state.notice == .microphoneOff
        Button(isOff ? "Open iOS Settings" : "Start Notetaker") { isOff ? actions.openSettings() : actions.start() }
            .buttonStyle(RelayButtonStyle(role: .primary, fullWidth: true))
    }

    private var recordingButtons: some View {
        HStack(spacing: 8) {
            CancelRecordingButton(startsArmed: state.startsArmed, action: actions.cancel)
            if state.phase != .recovered {
                let isPaused = state.phase != .recording
                Button(action: isPaused ? actions.resume : actions.pause) {
                    ZStack {
                        Text(isPaused ? "Resume" : "Pause").lineLimit(1)
                            .id(isPaused)
                            .transition(.relayDockSwap)
                    }
                }
                .buttonStyle(RelayButtonStyle(role: .secondary, fullWidth: true))
                .animation(RelayMotion.dockSwap, value: isPaused)
            }
            Button(action: actions.save) { Text("Save").font(RelayTextStyle.section.font) }
                .buttonStyle(RelayButtonStyle(role: .secondary, fullWidth: true))
        }
    }
}

/// Cancel throws the recording away, so the first tap asks "Confirm?" for
/// four seconds, as a note's Delete does (`TwoStepConfirmation`).
private struct CancelRecordingButton: View {
    var startsArmed = false
    let action: () -> Void

    @State private var confirmation = TwoStepConfirmation()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let armed = confirmation.isArmed
        Button {
            if confirmation.press() {
                action()
            } else {
                AccessibilityNotification.Announcement("Confirm cancel?").post()
            }
        } label: {
            RelaySwap(armed) { Text($0 ? "Confirm?" : "Cancel").lineLimit(1) }
        }
        .buttonStyle(RelayButtonStyle(role: .danger, fullWidth: true))
        .accessibilityLabel(armed ? "Confirm cancel" : "Cancel")
        .accessibilityHint(armed ? "Discards the recording" : "Asks you to confirm")
        .onChange(of: scenePhase) { if scenePhase != .active { confirmation.disarm() } }
        .onAppear { if startsArmed { _ = confirmation.press() } }
        .task(id: confirmation.armedAt) {
            guard confirmation.isArmed, !startsArmed else { return }
            try? await Task.sleep(for: .seconds(TwoStepConfirmation.armedDuration))
            if !Task.isCancelled { confirmation.disarm() }
        }
    }
}
