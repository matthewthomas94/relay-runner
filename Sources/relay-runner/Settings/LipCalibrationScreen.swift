import AppKit
import RelayAgentOrb
import SwiftUI

/// RR-665: where the user calibrates: a drawn person that follows their head,
/// the sentence to mouth and how many are done. Settings shows it in its
/// middle panel, and onboarding (RR-666) can show it as it is.
struct LipCalibrationScreen: View {
    let recorder: LipCalibrationRecorder
    /// Around the two text buttons at the bottom.
    let footerPadding: EdgeInsets
    var showsFooterDivider = false
    /// The user stops here and carries on another time.
    let onFinishLater: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation { RelayMotion.change(reduceMotion: reduceMotion) }

    /// What stands under the person: the title, the line below it and what
    /// is under both.
    private enum Stage: Hashable { case placing, recording, failed }
    private var stage: Stage {
        switch recorder.phase {
        case .placing: return .placing
        case .recording: return .recording
        case .failed: return .failed
        }
    }

    private var title: String {
        switch recorder.phase {
        case .placing: return "Fit your face in the frame"
        case .recording: return recorder.sentence?.text ?? ""
        case .failed: return "Lip calibration stopped"
        }
    }

    private struct Detail: Hashable {
        var text: String
        var isHint = false
    }
    private var detail: Detail {
        switch recorder.phase {
        case .placing: return Detail(text: "Small grey pictures of your face stay on this Mac until you delete them.")
        case .recording:
            return recorder.hint.map { Detail(text: $0.text, isHint: true) } ?? Detail(text: "Mouth it without making a sound.")
        case .failed(let reason): return Detail(text: reason)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            column
                .padding(.horizontal, GraphicalTheme.spaceM)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if showsFooterDivider { SettingsDivider() }
            footer
        }
        .onDisappear { recorder.stop() }
    }

    private var column: some View {
        VStack(spacing: 0) {
            LipCalibrationPersonView(recorder: recorder, reduceMotion: reduceMotion)
                .frame(width: AgentPersonBody.width, height: AgentPersonBody.height)
                .background(GraphicalTheme.neutral2)
                .clipShape(frameShape)
                .overlay(frameShape.strokeBorder(GraphicalTheme.neutral4, lineWidth: 1))
                .accessibilityHidden(true)

            RelaySwap(title, style: .text) { title in
                Text(title)
                    .font(AppTypography.font(.onboardingHero, size: 28))
                    .foregroundStyle(GraphicalTheme.neutral10)
                    // One line for every sentence, so that nothing moves.
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(height: 35)
            .padding(.top, GraphicalTheme.spaceXL)

            RelaySwap(detail, style: .text) { detail in
                Text(detail.text)
                    .font(AppTypography.font(.body))
                    .foregroundStyle(.white.opacity(detail.isHint ? 1 : 0.65))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(height: 20)
            .padding(.top, 10)

            RelaySwap(stage) { stage in
                switch stage {
                case .placing:
                    button("Start", isEnabled: recorder.isReady) { recorder.begin() }
                case .failed:
                    button("Try again") { recorder.restart() }
                case .recording:
                    LipCalibrationProgress(number: recorder.number, total: recorder.total)
                }
            }
            .frame(height: 36, alignment: .top)
            .padding(.top, GraphicalTheme.spaceXL)
        }
    }

    private var frameShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: GraphicalTheme.radiusM, style: .continuous)
    }

    private func button(_ title: String, isEnabled: Bool = true, action: @escaping () -> Void) -> some View {
        SettingsActionButton(
            title: title, icon: nil, prominence: .primary, isEnabled: isEnabled,
            labelMinWidth: 146 - 2 * SharedActionButtonMetrics.horizontalPadding, action: action)
    }

    private var footer: some View {
        HStack(spacing: 0) {
            if recorder.canRedo {
                LipCalibrationTextButton(title: "Redo last sentence", icon: .rotateCcw, iconLeads: true) { recorder.redo() }
                    .transition(.relayElement)
            }
            Spacer(minLength: GraphicalTheme.spaceM)
            LipCalibrationTextButton(title: "Finish later", icon: .arrowRight, action: onFinishLater)
        }
        .frame(height: 20)
        .padding(footerPadding)
        .animation(motion, value: recorder.canRedo)
    }
}

/// The recorded sentences as dots, with a ring for the one shown.
struct LipCalibrationProgress: View {
    let number: Int
    let total: Int

    var body: some View {
        VStack(spacing: GraphicalTheme.spaceS) {
            HStack(spacing: 6) {
                ForEach(1...max(total, 1), id: \.self) { index in
                    ZStack {
                        Circle().fill(GraphicalTheme.neutral5.opacity(0.66)).opacity(index > number ? 1 : 0)
                        Circle().fill(GraphicalTheme.neutral10).opacity(index < number ? 1 : 0)
                        Circle().strokeBorder(GraphicalTheme.neutral10, lineWidth: 1.5).opacity(index == number ? 1 : 0)
                    }
                    .frame(width: 8, height: 8)
                }
            }
            .animation(RelayMotion.hover, value: number)
            Text("\(number) of \(total)")
                .font(AppTypography.font(.caption))
                .monospacedDigit()
                .foregroundStyle(SettingsSurfaceColor.mutedText)
                .frame(height: 15)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sentence \(number) of \(total)")
    }
}

/// A text button like onboarding's Skip.
struct LipCalibrationTextButton: View {
    let title: String
    let icon: LucideIcon
    var iconLeads = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: GraphicalTheme.spaceXS) {
                if iconLeads { LucideImage(icon, size: GraphicalTheme.textS) }
                Text(title).lineLimit(1)
                if !iconLeads { LucideImage(icon, size: GraphicalTheme.textS) }
            }
            .padding(.horizontal, WorkspaceNavigationStyle.horizontalPadding)
            .padding(.vertical, WorkspaceNavigationStyle.verticalPadding)
            .background {
                FluxDotsBackground(
                    cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .standard, isVisible: isHovered)
            }
            .contentShape(RoundedRectangle(cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .continuous))
            .animation(RelayMotion.hover, value: isHovered)
        }
        .onHover { isHovered = $0 }
        .buttonStyle(.graphicalPress)
        .font(AppTypography.font(.body))
        .foregroundStyle(.white.opacity(0.72))
        // The label sits on the margin; its hover reaches past it.
        .padding(.horizontal, -WorkspaceNavigationStyle.horizontalPadding)
        .padding(.vertical, -WorkspaceNavigationStyle.verticalPadding)
    }
}

/// The dots of the person. The camera is on while they are on screen, and off
/// as soon as the window is closed, hidden or covered.
private struct LipCalibrationPersonView: NSViewRepresentable {
    let recorder: LipCalibrationRecorder
    let reduceMotion: Bool

    final class Coordinator { var reduceMotion = false }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SettingsAgentParticleHostView {
        let view = SettingsAgentParticleHostView(person: { [weak recorder, coordinator = context.coordinator] time in
            recorder?.person(at: time, reduceMotion: coordinator.reduceMotion) ?? AgentPersonPose(presence: 0)
        })
        view.onVisibilityChange = { [weak recorder] isVisible in
            // Told in the middle of a layout.
            DispatchQueue.main.async { if isVisible { recorder?.start() } else { recorder?.stop() } }
        }
        return view
    }

    func updateNSView(_ view: SettingsAgentParticleHostView, context: Context) {
        context.coordinator.reduceMotion = reduceMotion
        // The person still follows the user with Reduce Motion, so the field runs.
        view.update(theme: .idle, reduceMotion: false)
    }

    static func dismantleNSView(_ view: SettingsAgentParticleHostView, coordinator: Coordinator) {
        view.onVisibilityChange = nil
        view.stop()
    }
}

/// The screen in Settings' middle panel, under a heading that leads back.
struct LipCalibrationSettingsPage: View {
    let recorder: LipCalibrationRecorder
    let onClose: () -> Void

    var body: some View {
        LipCalibrationScreen(
            recorder: recorder,
            footerPadding: EdgeInsets(top: 11, leading: 22, bottom: 10, trailing: 22),
            showsFooterDivider: true,
            onFinishLater: onClose
        )
        .overlay(alignment: .topLeading) {
            Button(action: onClose) {
                HStack(spacing: GraphicalTheme.spaceXS) {
                    LucideImage(.chevronLeft, size: GraphicalTheme.textS)
                    Text("Lip calibration").font(AppTypography.font(.sectionHeading))
                }
                .foregroundStyle(SettingsSurfaceColor.primaryText)
                .frame(height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.graphicalPress)
            .padding(20)
            .accessibilityLabel("Back to Transcription settings")
        }
    }
}
