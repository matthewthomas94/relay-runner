import AppKit
import CoreImage
import Observation
import QuartzCore
import SwiftUI

struct OnboardingIntroFrame: Equatable {
    let activePhrase: String
    let text: String
    let cursorVisible: Bool
    let textOpacity: CGFloat
    let textBlurRadius: CGFloat
    let dotFieldProgress: CGFloat
    let dotFieldOpacity: CGFloat
    let isComplete: Bool

    var renderedText: String {
        text
    }

    var cursorOpacity: CGFloat {
        cursorVisible ? 1 : OnboardingCursorBlink.minimumOpacity
    }
}

struct OnboardingIntroCompletionPlan: Equatable {
    let startsTimeline: Bool
    let cleansUpSurface: Bool
    let performsHandoff: Bool
}

enum OnboardingIntroPolicy {
    static let notchLabel = "Getting started"
    /// RR-583: the detached window's name in Mission Control and the Window menu.
    static let windowTitle = "Set up Relay Runner"

    static func shouldPlayAutomaticIntro(
        hasOnboarded: Bool,
        wasInterrupted: Bool,
        reduceMotion: Bool
    ) -> Bool {
        !hasOnboarded && !wasInterrupted && !reduceMotion
    }

    static func completionPlan(
        revealCompleted: Bool,
        skipRequested: Bool,
        timelineComplete: Bool,
        isCompleting: Bool
    ) -> OnboardingIntroCompletionPlan {
        guard !isCompleting else {
            return OnboardingIntroCompletionPlan(
                startsTimeline: false,
                cleansUpSurface: false,
                performsHandoff: false
            )
        }
        let shouldComplete = skipRequested || timelineComplete
        return OnboardingIntroCompletionPlan(
            startsTimeline: revealCompleted && !shouldComplete,
            cleansUpSurface: false,
            performsHandoff: shouldComplete
        )
    }
}

protocol OnboardingIntroPresenting: AnyObject {
    func present(completion: @escaping () -> Void)
    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void)
    /// RR-514: permission and tutorial steps carry the corner Skip button;
    /// every other step shows none.
    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void,
                                 skipAction: (() -> Void)?)
    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void,
                                 skipAction: (() -> Void)?,
                                 managedActions: OnboardingPermissionManagedActions?)
    func presentAgentChoicePrompt(selectedProvider: GeneralConfig.AgentProvider,
                                  codexAction: @escaping () -> Void,
                                  claudeAction: @escaping () -> Void)
    /// RR-661: `selected` is the saved answer or the current setting; nil
    /// chooses neither in advance.
    func presentTrueWhisperPrompt(selected: OnboardingResumeState.TrueWhisperAnswer?,
                                  useAction: @escaping () -> Void,
                                  notNowAction: @escaping () -> Void)
    /// RR-666: offers to calibrate lip reading, or says where it stands.
    func presentLipCalibrationPrompt(_ calibration: LipCalibration,
                                     calibrateAction: @escaping () -> Void,
                                     moveOnAction: @escaping () -> Void)
    func presentLipCalibrationScreen(_ recorder: LipCalibrationRecorder,
                                     finishLaterAction: @escaping () -> Void)
    /// The last sentence is recorded.
    func presentLipCalibrationDone(continueAction: @escaping () -> Void)
    func presentRuntimePrompt(_ presentation: OnboardingRuntimePromptPresentation,
                              retryAction: @escaping () -> Void)
    /// RR-565: a failed runtime step also offers Finish later.
    func presentRuntimePrompt(_ presentation: OnboardingRuntimePromptPresentation,
                              retryAction: @escaping () -> Void,
                              finishLaterAction: (() -> Void)?)
    /// RR-620: `continueAction` is the signed-in step's Continue; nil while
    /// not signed in.
    func presentAgentLoginPrompt(_ presentation: OnboardingAgentLoginPromptPresentation,
                                 continueAction: (() -> Void)?,
                                 signInAction: @escaping () -> Void)
    func presentAgentLoginPrompt(_ presentation: OnboardingAgentLoginPromptPresentation,
                                 continueAction: (() -> Void)?,
                                 signInAction: @escaping () -> Void,
                                 continueWithoutSignInAction: (() -> Void)?)
    /// Shows the provider's login command running in the embedded terminal.
    func presentAgentLoginTerminal(_ login: any ProviderLoginRunning,
                                   cancelAction: @escaping () -> Void)
    func presentWorkspacePrompt(currentPath: String,
                                continueAction: @escaping () -> Void,
                                browseAction: @escaping () -> Void)
    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void)
    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void,
                         recordingActions: OnboardingTutorialRecordingActions?)
    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void,
                         recordingActions: OnboardingTutorialRecordingActions?,
                         skipAction: (() -> Void)?)
    func dismiss(completion: @escaping () -> Void)
    /// RR-583: the detached window's red button.
    func setWindowCloseHandler(_ handler: @escaping () -> Void)
}

extension OnboardingIntroPresenting {
    /// Presenters without a window ignore it.
    func setWindowCloseHandler(_ handler: @escaping () -> Void) {}

    /// Only presenters given an `OnboardingTrueWhisper` are asked to show it.
    func presentTrueWhisperPrompt(selected: OnboardingResumeState.TrueWhisperAnswer?,
                                  useAction: @escaping () -> Void,
                                  notNowAction: @escaping () -> Void) {}

    /// Only presenters given an `OnboardingTrueWhisper` with a calibration are
    /// asked to show it.
    func presentLipCalibrationPrompt(_ calibration: LipCalibration,
                                     calibrateAction: @escaping () -> Void,
                                     moveOnAction: @escaping () -> Void) {}
    func presentLipCalibrationScreen(_ recorder: LipCalibrationRecorder,
                                     finishLaterAction: @escaping () -> Void) {}
    func presentLipCalibrationDone(continueAction: @escaping () -> Void) {}

    /// Presenters without a Finish later button ignore it.
    func presentRuntimePrompt(_ presentation: OnboardingRuntimePromptPresentation,
                              retryAction: @escaping () -> Void,
                              finishLaterAction: (() -> Void)?) {
        presentRuntimePrompt(presentation, retryAction: retryAction)
    }

    /// Presenters without a Skip button ignore it.
    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void,
                                 skipAction: (() -> Void)?) {
        presentPermissionPrompt(presentation, action: action)
    }

    /// Presenters without managed-Mac buttons ignore them.
    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void,
                                 skipAction: (() -> Void)?,
                                 managedActions: OnboardingPermissionManagedActions?) {
        presentPermissionPrompt(presentation, action: action, skipAction: skipAction)
    }

    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void,
                         recordingActions: OnboardingTutorialRecordingActions?,
                         skipAction: (() -> Void)?) {
        presentTutorial(presentation, retryAction: retryAction, recordingActions: recordingActions)
    }

    /// Presenters without recording-step buttons ignore them.
    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void,
                         recordingActions: OnboardingTutorialRecordingActions?) {
        presentTutorial(presentation, retryAction: retryAction)
    }

    /// Presenters without a "Continue without sign-in" affordance ignore it.
    func presentAgentLoginPrompt(_ presentation: OnboardingAgentLoginPromptPresentation,
                                 continueAction: (() -> Void)?,
                                 signInAction: @escaping () -> Void,
                                 continueWithoutSignInAction: (() -> Void)?) {
        presentAgentLoginPrompt(
            presentation,
            continueAction: continueAction,
            signInAction: signInAction
        )
    }
}

struct OnboardingRuntimePromptPresentation: Equatable {
    let provider: GeneralConfig.AgentProvider
    let status: RelaySetupInstaller.Status
    /// RR-570: what setup is downloading, one bar per item.
    var downloads = SetupDownloadOverview(rows: [])
}

struct OnboardingAgentLoginPromptPresentation: Equatable {
    let provider: GeneralConfig.AgentProvider
    let signedIn: Bool
    let message: String?
    /// A sign-in attempt did not finish; the button offers Try again.
    var retry = false
}

enum OnboardingPromptTransitionPolicy: Equatable {
    case immediate
    case fadeBlur
}

enum OnboardingPromptPhase: CaseIterable, Equatable {
    case permission
    case trueWhisper
    case lipCalibration
    case agentChoice
    case runtime
    case agentLogin
    case workspace
    case tutorial

    var transitionPolicy: OnboardingPromptTransitionPolicy {
        .fadeBlur
    }
}

enum OnboardingIntroPromptCopy {
    static let agentChoice = "Which coding agent should Relay Runner start with? /"
    static let workspace = "Choose your workspace /"
    static let trueWhisper = "TrueWhisper /"
    static let lipCalibration = "Calibrate lip reading /"
    static let lipCalibrationDone = "That's all of them /"

    static func runtime(_ presentation: OnboardingRuntimePromptPresentation) -> String {
        switch presentation.status {
        case .failed:
            return "\(presentation.provider.displayName) setup needs attention /"
        case .succeeded:
            return "\(presentation.provider.displayName) is ready /"
        case .idle, .running:
            return "Preparing \(presentation.provider.displayName) /"
        }
    }

    static func agentLogin(_ presentation: OnboardingAgentLoginPromptPresentation) -> String {
        presentation.signedIn
            ? "\(signedInTitle(presentation.provider)) /"
            : "\(signInTitle(presentation.provider)) /"
    }

    /// Signed in already, the title says so; the subtitle offers the choice.
    static func signedInTitle(_ provider: GeneralConfig.AgentProvider) -> String {
        switch provider {
        case .claude: return "Signed in to Claude"
        case .codex: return "Signed in with ChatGPT"
        }
    }

    /// RR-572: Codex signs in with a ChatGPT account, so it says so.
    static func signInTitle(_ provider: GeneralConfig.AgentProvider) -> String {
        switch provider {
        case .claude: return "Sign in to Claude"
        case .codex: return "Sign in with ChatGPT"
        }
    }
}

enum OnboardingPromptTiming {
    static let typingInterval: TimeInterval = 0.065 / 2.25
    static let initialHold: TimeInterval = 0.36
    static let finalHold: TimeInterval = 0.32
}

enum OnboardingPostTitleTransition {
    static let fadeOutDuration: TimeInterval = 0.24 * RelayMotion.durationScale
    static let fadeInDuration: TimeInterval = 0.24 * RelayMotion.durationScale
    /// The copy rests off screen for a beat between phrases.
    static let swapGap: TimeInterval = RelayMotion.replacementGap
    static let blurRadius: CGFloat = 6
    /// Whole onboarding pages contract and expand like other surfaces
    /// while blurring as far as the hero copy does between phrases.
    static let contentStyle = RelayMotion.Style(
        hiddenScale: RelayMotion.Style.surface.hiddenScale,
        blurRadius: blurRadius
    )

    static var duration: TimeInterval {
        fadeOutDuration + swapGap + fadeInDuration
    }
}

enum OnboardingIntroTimeline {
    static let phrases = [
        "Relay Runner",
        "First thing’s first",
        "I need a few permissions",
    ]
    static let initialBrandHold: TimeInterval = 0.70
    static let typingInterval = OnboardingPromptTiming.typingInterval
    static let brandSettle = OnboardingPromptTiming.initialHold
    static let phraseHold: TimeInterval = 1.05
    static let dotFieldTravel: TimeInterval = 4.00
    // Trimmed by the phrase swaps' resting beats to keep the intro under 9s.
    static let finalPhraseHold: TimeInterval = 1.40
    static let cursorBlinkPeriod: TimeInterval = 0.8

    static var duration: TimeInterval {
        let brandCount = Double(phraseGraphemes(phrases[0]).count)
        return initialBrandHold
            + max(0, brandCount - 1) * typingInterval
            + dotFieldTravel
            + brandSettle
            + OnboardingPostTitleTransition.duration
            + phraseHold
            + OnboardingPostTitleTransition.duration
            + finalPhraseHold
    }

    static func frame(at elapsed: TimeInterval) -> OnboardingIntroFrame {
        let timelineElapsed = max(0, elapsed)
        guard elapsed < duration else {
            return frame(
                phrase: phrases.last ?? "",
                visible: phraseGraphemes(phrases.last ?? ""),
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                isComplete: true
            )
        }

        var cursor = timelineElapsed
        let brand = phrases[0]
        let brandGraphemes = phraseGraphemes(brand)

        if cursor < initialBrandHold {
            return frame(
                phrase: brand,
                visible: Array(brandGraphemes.prefix(1)),
                compactCursor: true,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                dotFieldOpacity: 0
            )
        }
        cursor -= initialBrandHold

        let brandTypeDuration = Double(max(0, brandGraphemes.count - 1)) * typingInterval
        if cursor < brandTypeDuration {
            let visibleCount = min(
                brandGraphemes.count,
                1 + Int(cursor / typingInterval)
            )
            return frame(
                phrase: brand,
                visible: Array(brandGraphemes.prefix(visibleCount)),
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                dotFieldOpacity: 0
            )
        }
        cursor -= brandTypeDuration

        if cursor < dotFieldTravel {
            let progress = CGFloat(easeInOut(cursor / dotFieldTravel))
            return frame(
                phrase: brand,
                visible: brandGraphemes,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                dotFieldProgress: progress,
                dotFieldOpacity: progress
            )
        }
        cursor -= dotFieldTravel

        if cursor < brandSettle {
            return frame(
                phrase: brand,
                visible: brandGraphemes,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                dotFieldProgress: 1,
                dotFieldOpacity: 1
            )
        }
        cursor -= brandSettle

        if cursor < OnboardingPostTitleTransition.fadeOutDuration {
            let phase = CGFloat(easeInOut(cursor / OnboardingPostTitleTransition.fadeOutDuration))
            return frame(
                phrase: brand,
                visible: brandGraphemes,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                textOpacity: 1 - phase,
                textBlurRadius: phase * OnboardingPostTitleTransition.blurRadius,
                dotFieldProgress: 1,
                dotFieldOpacity: 1 - phase
            )
        }
        cursor -= OnboardingPostTitleTransition.fadeOutDuration

        let firstCopy = phrases[1]
        let firstCopyGraphemes = phraseGraphemes(firstCopy)
        if cursor < OnboardingPostTitleTransition.swapGap {
            return frame(
                phrase: firstCopy,
                visible: firstCopyGraphemes,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                textOpacity: 0,
                textBlurRadius: OnboardingPostTitleTransition.blurRadius
            )
        }
        cursor -= OnboardingPostTitleTransition.swapGap

        if cursor < OnboardingPostTitleTransition.fadeInDuration {
            let phase = CGFloat(easeInOut(cursor / OnboardingPostTitleTransition.fadeInDuration))
            return frame(
                phrase: firstCopy,
                visible: firstCopyGraphemes,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                textOpacity: phase,
                textBlurRadius: (1 - phase) * OnboardingPostTitleTransition.blurRadius
            )
        }
        cursor -= OnboardingPostTitleTransition.fadeInDuration

        if cursor < phraseHold {
            return frame(
                phrase: firstCopy,
                visible: firstCopyGraphemes,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed)
            )
        }
        cursor -= phraseHold

        if cursor < OnboardingPostTitleTransition.fadeOutDuration {
            let phase = CGFloat(easeInOut(cursor / OnboardingPostTitleTransition.fadeOutDuration))
            return frame(
                phrase: firstCopy,
                visible: firstCopyGraphemes,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                textOpacity: 1 - phase,
                textBlurRadius: phase * OnboardingPostTitleTransition.blurRadius
            )
        }
        cursor -= OnboardingPostTitleTransition.fadeOutDuration

        let finalCopy = phrases[2]
        let finalCopyGraphemes = phraseGraphemes(finalCopy)
        if cursor < OnboardingPostTitleTransition.swapGap {
            return frame(
                phrase: finalCopy,
                visible: finalCopyGraphemes,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                textOpacity: 0,
                textBlurRadius: OnboardingPostTitleTransition.blurRadius
            )
        }
        cursor -= OnboardingPostTitleTransition.swapGap

        if cursor < OnboardingPostTitleTransition.fadeInDuration {
            let phase = CGFloat(easeInOut(cursor / OnboardingPostTitleTransition.fadeInDuration))
            return frame(
                phrase: finalCopy,
                visible: finalCopyGraphemes,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                textOpacity: phase,
                textBlurRadius: (1 - phase) * OnboardingPostTitleTransition.blurRadius
            )
        }
        cursor -= OnboardingPostTitleTransition.fadeInDuration

        return frame(
            phrase: finalCopy,
            visible: finalCopyGraphemes,
            cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed)
        )
    }

    private static func frame(
        phrase: String,
        visible: [Character],
        compactCursor: Bool = false,
        cursorVisible: Bool = true,
        textOpacity: CGFloat = 1,
        textBlurRadius: CGFloat = 0,
        dotFieldProgress: CGFloat = 0,
        dotFieldOpacity: CGFloat = 0,
        isComplete: Bool = false
    ) -> OnboardingIntroFrame {
        let prefix = String(visible)
        let text = if prefix.isEmpty {
            "/"
        } else if compactCursor {
            "\(prefix)/"
        } else {
            "\(prefix) /"
        }
        return OnboardingIntroFrame(
            activePhrase: phrase,
            text: text,
            cursorVisible: cursorVisible,
            textOpacity: min(max(textOpacity, 0), 1),
            textBlurRadius: max(textBlurRadius, 0),
            dotFieldProgress: min(max(dotFieldProgress, 0), 1),
            dotFieldOpacity: min(max(dotFieldOpacity, 0), 1),
            isComplete: isComplete
        )
    }

    private static func phraseGraphemes(_ phrase: String) -> [Character] {
        Array(phrase)
    }

    static func easeInOut(_ progress: Double) -> Double {
        let clamped = min(max(progress, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }
}

enum OnboardingCursorBlink {
    static let minimumOpacity: CGFloat = 0.5

    static func opacity(at elapsed: TimeInterval, reduceMotion: Bool = false) -> CGFloat {
        if reduceMotion {
            return 0.82
        }

        let cycle = max(0, elapsed).truncatingRemainder(dividingBy: OnboardingIntroTimeline.cursorBlinkPeriod)
        let progress = cycle / OnboardingIntroTimeline.cursorBlinkPeriod
        let wave = 0.5 + 0.5 * cos(progress * .pi * 2)
        let eased = CGFloat(OnboardingIntroTimeline.easeInOut(wave))
        return minimumOpacity + (1 - minimumOpacity) * eased
    }

    static func isVisible(at elapsed: TimeInterval) -> Bool {
        opacity(at: elapsed) >= (minimumOpacity + (1 - minimumOpacity) / 2)
    }
}

enum OnboardingPromptTransitionTimeline {
    static let initialHold = OnboardingPromptTiming.initialHold
    static let finalHold = OnboardingPromptTiming.finalHold

    static func duration(from source: String, to target: String) -> TimeInterval {
        guard !phrase(from: source).isEmpty || !phrase(from: target).isEmpty else { return 0 }
        return initialHold
            + OnboardingPostTitleTransition.duration
            + finalHold
    }

    static func frame(from source: String, to target: String, at elapsed: TimeInterval) -> OnboardingIntroFrame {
        let sourcePhrase = phrase(from: source)
        let targetPhrase = phrase(from: target)
        let timelineElapsed = max(0, elapsed)
        guard sourcePhrase != targetPhrase else {
            return makeFrame(
                phrase: targetPhrase,
                visible: targetPhrase,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                isComplete: true
            )
        }

        var cursor = timelineElapsed
        if cursor < initialHold {
            return makeFrame(
                phrase: sourcePhrase,
                visible: sourcePhrase,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed)
            )
        }
        cursor -= initialHold

        if cursor < OnboardingPostTitleTransition.fadeOutDuration {
            let phase = CGFloat(OnboardingIntroTimeline.easeInOut(
                cursor / OnboardingPostTitleTransition.fadeOutDuration
            ))
            return makeFrame(
                phrase: sourcePhrase,
                visible: sourcePhrase,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                textOpacity: 1 - phase,
                textBlurRadius: phase * OnboardingPostTitleTransition.blurRadius
            )
        }
        cursor -= OnboardingPostTitleTransition.fadeOutDuration

        if cursor < OnboardingPostTitleTransition.swapGap {
            return makeFrame(
                phrase: targetPhrase,
                visible: targetPhrase,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                textOpacity: 0,
                textBlurRadius: OnboardingPostTitleTransition.blurRadius
            )
        }
        cursor -= OnboardingPostTitleTransition.swapGap

        if cursor < OnboardingPostTitleTransition.fadeInDuration {
            let phase = CGFloat(OnboardingIntroTimeline.easeInOut(
                cursor / OnboardingPostTitleTransition.fadeInDuration
            ))
            return makeFrame(
                phrase: targetPhrase,
                visible: targetPhrase,
                cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
                textOpacity: phase,
                textBlurRadius: (1 - phase) * OnboardingPostTitleTransition.blurRadius
            )
        }
        cursor -= OnboardingPostTitleTransition.fadeInDuration

        return makeFrame(
            phrase: targetPhrase,
            visible: targetPhrase,
            cursorVisible: OnboardingCursorBlink.isVisible(at: timelineElapsed),
            isComplete: cursor >= finalHold
        )
    }

    static func presentationFrame(
        from source: String,
        to target: String,
        at elapsed: TimeInterval,
        reduceMotion: Bool
    ) -> OnboardingIntroFrame {
        guard reduceMotion else {
            return frame(from: source, to: target, at: elapsed)
        }
        let targetPhrase = phrase(from: target)
        return makeFrame(
            phrase: targetPhrase,
            visible: targetPhrase,
            cursorVisible: true,
            isComplete: true
        )
    }

    static func phrase(from text: String) -> [Character] {
        var normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasSuffix("/") {
            normalized.removeLast()
            normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return Array(normalized)
    }

    private static func makeFrame(
        phrase: [Character],
        visible: [Character],
        cursorVisible: Bool = true,
        textOpacity: CGFloat = 1,
        textBlurRadius: CGFloat = 0,
        isComplete: Bool = false
    ) -> OnboardingIntroFrame {
        let prefix = String(visible)
        return OnboardingIntroFrame(
            activePhrase: String(phrase),
            text: prefix.isEmpty ? "/" : "\(prefix) /",
            cursorVisible: cursorVisible,
            textOpacity: min(max(textOpacity, 0), 1),
            textBlurRadius: max(textBlurRadius, 0),
            dotFieldProgress: 0,
            dotFieldOpacity: 0,
            isComplete: isComplete
        )
    }

}

struct OnboardingPromptTransitionQueue: Equatable {
    private(set) var activeTarget: String
    private(set) var pendingTarget: String?

    mutating func request(_ target: String) {
        if target == activeTarget {
            pendingTarget = nil
        } else {
            pendingTarget = target
        }
    }

    mutating func beginPendingTransition() -> (source: String, target: String)? {
        guard let pendingTarget else { return nil }
        let transition = (source: activeTarget, target: pendingTarget)
        activeTarget = pendingTarget
        self.pendingTarget = nil
        return transition
    }
}

enum OnboardingFlowMotion {
    static let surfaceTransitionDuration = RelayMotion.replacementDelay + RelayMotion.enterDuration
    static let contentTransitionDuration: TimeInterval = 0.42 * RelayMotion.durationScale
    static let controlsRevealDuration: TimeInterval = 0.36 * RelayMotion.durationScale
    static let completedStepHold: TimeInterval = 0.85

    static var contentAnimation: Animation {
        RelayMotion.changeCurve.animation(duration: contentTransitionDuration)
    }

    static func contentAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? RelayMotion.change(reduceMotion: true) : contentAnimation
    }
}

enum OnboardingIntroTextLayout {
    static let lineHeight: CGFloat = 66
    static let referenceWorkspaceHeight: CGFloat = 736
    static let referenceTextTop: CGFloat = 325

    static func permissionControlsTop(forHeight height: CGFloat) -> CGFloat {
        let scale = height / referenceWorkspaceHeight
        return (referenceTextTop + lineHeight + 54) * scale
    }

    /// Hero copy contracts as it fades out and expands as the next phrase
    /// fades in, matching every other text swap.
    static func swapScale(forOpacity opacity: CGFloat, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion else { return 1 }
        return 1 - (1 - min(max(opacity, 0), 1)) * (1 - RelayMotion.Style.text.hiddenScale)
    }

    static func drawRect(
        in layoutFrame: CGRect,
        reserveWidth: CGFloat,
        visibleWidth: CGFloat
    ) -> CGRect {
        let scale = layoutFrame.height / referenceWorkspaceHeight
        return CGRect(
            x: layoutFrame.midX - reserveWidth / 2,
            y: layoutFrame.minY + referenceTextTop * scale,
            width: max(reserveWidth, visibleWidth),
            height: lineHeight * scale
        )
    }
}

private struct OnboardingIntroPromptContentLayout<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            content
                .frame(maxWidth: .infinity)
                .padding(
                    .top,
                    OnboardingIntroTextLayout.permissionControlsTop(forHeight: proxy.size.height)
                )
        }
    }
}

final class OnboardingIntroController: OnboardingIntroPresenting {
    private var panel: BoardOverlayPanel?
    private weak var revealContainer: BoardRevealContainerView?
    private weak var rootView: OnboardingIntroRootView?
    private var timelineTimer: Timer?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var startedAt: CFTimeInterval?
    private var cinematicCompletion: (() -> Void)?
    private var cinematicHandoffInProgress = false
    private var lastPromptText = ""
    private var windowCloseHandler: (() -> Void)?
    /// Set by the red button, so the dismiss it leads to hides the window at
    /// once, as the Workspace's does, rather than flying it to the notch.
    private var closesImmediately = false
    private var isDismissing = false

    deinit {
        timelineTimer?.invalidate()
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        rootView?.stopAnimations()
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    func present(completion: @escaping () -> Void) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            completion()
            return
        }

        cinematicCompletion = completion
        cinematicHandoffInProgress = false

        let surface = ensureSurface()
        surface.rootView.showCinematic()
        let initialFrame = OnboardingIntroTimeline.frame(at: 0)
        lastPromptText = initialFrame.text
        surface.rootView.timelineFrame = initialFrame
        installSkipMonitors()

        let startTimeline = { [weak self] in
            guard let self,
                  OnboardingIntroPolicy.completionPlan(
                    revealCompleted: true,
                    skipRequested: false,
                    timelineComplete: false,
                    isCompleting: self.cinematicHandoffInProgress
                  ).startsTimeline else { return }
            self.startTimeline()
        }

        if surface.didCreate {
            reveal(surface.container, completion: startTimeline)
        } else {
            startTimeline()
        }
    }

    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void) {
        presentPermissionPrompt(presentation, action: action, skipAction: nil, managedActions: nil)
    }

    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void,
                                 skipAction: (() -> Void)?) {
        presentPermissionPrompt(presentation, action: action, skipAction: skipAction, managedActions: nil)
    }

    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void,
                                 skipAction: (() -> Void)?,
                                 managedActions: OnboardingPermissionManagedActions?) {
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let surface = ensureSurface()
        surface.rootView.showPermissionPrompt(
            presentation,
            transitionFrom: lastPromptText,
            action: action,
            skipAction: skipAction,
            managedActions: managedActions
        )
        lastPromptText = presentation.prompt

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func presentAgentChoicePrompt(selectedProvider: GeneralConfig.AgentProvider,
                                  codexAction: @escaping () -> Void,
                                  claudeAction: @escaping () -> Void) {
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let surface = ensureSurface()
        let prompt = OnboardingIntroPromptCopy.agentChoice
        surface.rootView.showAgentChoicePrompt(
            selectedProvider: selectedProvider,
            transitionFrom: lastPromptText,
            codexAction: codexAction,
            claudeAction: claudeAction
        )
        lastPromptText = prompt

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func presentTrueWhisperPrompt(selected: OnboardingResumeState.TrueWhisperAnswer?,
                                  useAction: @escaping () -> Void,
                                  notNowAction: @escaping () -> Void) {
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let surface = ensureSurface()
        surface.rootView.showTrueWhisperPrompt(
            selected: selected,
            transitionFrom: lastPromptText,
            useAction: useAction,
            notNowAction: notNowAction
        )
        lastPromptText = OnboardingIntroPromptCopy.trueWhisper

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func presentLipCalibrationPrompt(_ calibration: LipCalibration,
                                     calibrateAction: @escaping () -> Void,
                                     moveOnAction: @escaping () -> Void) {
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let surface = ensureSurface()
        surface.rootView.showLipCalibrationPrompt(
            calibration,
            transitionFrom: lastPromptText,
            calibrateAction: calibrateAction,
            moveOnAction: moveOnAction
        )
        lastPromptText = OnboardingIntroPromptCopy.lipCalibration

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func presentLipCalibrationScreen(_ recorder: LipCalibrationRecorder,
                                     finishLaterAction: @escaping () -> Void) {
        let surface = ensureSurface()
        surface.rootView.showLipCalibrationScreen(recorder, finishLaterAction: finishLaterAction)

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func presentLipCalibrationDone(continueAction: @escaping () -> Void) {
        let surface = ensureSurface()
        surface.rootView.showLipCalibrationDone(transitionFrom: lastPromptText, continueAction: continueAction)
        lastPromptText = OnboardingIntroPromptCopy.lipCalibrationDone

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func presentRuntimePrompt(_ presentation: OnboardingRuntimePromptPresentation,
                              retryAction: @escaping () -> Void) {
        presentRuntimePrompt(presentation, retryAction: retryAction, finishLaterAction: nil)
    }

    func presentRuntimePrompt(_ presentation: OnboardingRuntimePromptPresentation,
                              retryAction: @escaping () -> Void,
                              finishLaterAction: (() -> Void)?) {
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let surface = ensureSurface()
        let prompt = OnboardingIntroPromptCopy.runtime(presentation)
        surface.rootView.showRuntimePrompt(
            presentation,
            transitionFrom: lastPromptText,
            retryAction: retryAction,
            finishLaterAction: finishLaterAction
        )
        lastPromptText = prompt

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func presentAgentLoginPrompt(_ presentation: OnboardingAgentLoginPromptPresentation,
                                 continueAction: (() -> Void)?,
                                 signInAction: @escaping () -> Void) {
        presentAgentLoginPrompt(
            presentation,
            continueAction: continueAction,
            signInAction: signInAction,
            continueWithoutSignInAction: nil
        )
    }

    func presentAgentLoginPrompt(_ presentation: OnboardingAgentLoginPromptPresentation,
                                 continueAction: (() -> Void)?,
                                 signInAction: @escaping () -> Void,
                                 continueWithoutSignInAction: (() -> Void)?) {
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let surface = ensureSurface()
        let prompt = OnboardingIntroPromptCopy.agentLogin(presentation)
        surface.rootView.showAgentLoginPrompt(
            presentation,
            transitionFrom: lastPromptText,
            continueAction: continueAction,
            signInAction: signInAction,
            continueWithoutSignInAction: continueWithoutSignInAction
        )
        lastPromptText = prompt

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func presentAgentLoginTerminal(_ login: any ProviderLoginRunning,
                                   cancelAction: @escaping () -> Void) {
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let surface = ensureSurface()
        let prompt = OnboardingIntroPromptCopy.agentLogin(
            OnboardingAgentLoginPromptPresentation(provider: login.provider, signedIn: false, message: nil)
        )
        surface.rootView.showAgentLoginTerminal(
            login,
            title: prompt,
            transitionFrom: lastPromptText,
            cancelAction: cancelAction
        )
        lastPromptText = prompt

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func presentWorkspacePrompt(currentPath: String,
                                continueAction: @escaping () -> Void,
                                browseAction: @escaping () -> Void) {
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let surface = ensureSurface()
        surface.rootView.showWorkspacePrompt(
            currentPath: currentPath,
            transitionFrom: lastPromptText,
            continueAction: continueAction,
            browseAction: browseAction
        )
        lastPromptText = OnboardingIntroPromptCopy.workspace

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void) {
        presentTutorial(presentation, retryAction: retryAction, recordingActions: nil)
    }

    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void,
                         recordingActions: OnboardingTutorialRecordingActions?) {
        presentTutorial(presentation, retryAction: retryAction, recordingActions: recordingActions, skipAction: nil)
    }

    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void,
                         recordingActions: OnboardingTutorialRecordingActions?,
                         skipAction: (() -> Void)?) {
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let surface = ensureSurface()
        surface.rootView.showTutorial(
            presentation,
            retryAction: retryAction,
            recordingActions: recordingActions,
            skipAction: skipAction
        )

        guard surface.didCreate else { return }
        reveal(surface.container)
    }

    func dismiss(completion: @escaping () -> Void) {
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let panel = panel
        let container = revealContainer
        let closesImmediately = closesImmediately
        self.closesImmediately = false
        isDismissing = true

        let complete: () -> Void = { [weak self, weak panel] in
            self?.rootView?.stopAnimations()
            panel?.orderOut(nil)
            panel?.contentView = nil
            self?.panel = nil
            self?.revealContainer = nil
            self?.rootView = nil
            self?.isDismissing = false
            completion()
        }

        guard let panel, let container else {
            complete()
            return
        }
        if closesImmediately {
            panel.closeImmediately(completion: complete)
            return
        }
        // RR-583: like the Workspace, a detached window flies back under the
        // notch, then closes into it.
        panel.dockRevealedSurface(container) { [weak self] in
            self?.rootView?.chromeModel.isDetached = false
            container.animateDismiss(completion: complete)
        }
    }

    func setWindowCloseHandler(_ handler: @escaping () -> Void) {
        windowCloseHandler = handler
    }

    private func requestWindowClose() {
        guard let windowCloseHandler, !isDismissing else { return }
        closesImmediately = true
        windowCloseHandler()
        // A handler that does not dismiss leaves the next close animated.
        if !isDismissing { closesImmediately = false }
    }

    /// RR-583: the surface reveals from the notch as the Workspace does, then
    /// drops out of it into the same detached window.
    private func reveal(_ container: BoardRevealContainerView, completion: @escaping () -> Void = {}) {
        DispatchQueue.main.async { [weak self, weak container] in
            container?.animateReveal(
                firstMotion: {},
                surfaceExpanded: { self?.detachAfterReveal() },
                completion: completion
            )
        }
    }

    private func detachAfterReveal() {
        guard !isDismissing,
              let panel, panel.presentation == .docked,
              let container = revealContainer, panel.contentView === container else { return }
        panel.detachRevealedSurface(
            container,
            to: panel.detachTarget(fallbackScreen: Self.currentMouseScreen())
        )
        // A standard window now, so it comes forward with Relay Runner.
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func ensureSurface() -> (rootView: OnboardingIntroRootView, container: BoardRevealContainerView, didCreate: Bool) {
        if let rootView, let revealContainer {
            return (rootView, revealContainer, false)
        }

        let p = BoardOverlayPanel()
        // First-run setup is modal. Giving its fresh panel key eligibility on
        // every presentation keeps SwiftUI button hit-testing reliable after
        // earlier onboarding panels have been dismissed for System Settings.
        p.keyEligible = true
        p.title = OnboardingIntroPolicy.windowTitle
        p.closeRequestHandler = { [weak self] in self?.requestWindowClose() }
        let screen = Self.currentMouseScreen() ?? NSScreen.main
        // RR-583: the Workspace's docked surface, which detaches into its
        // window once the reveal has opened.
        if let screen {
            p.reframeDocked(to: BoardOverlayPanel.dockedFrame(on: screen))
        }
        let contentFrame = NSRect(origin: .zero, size: p.frame.size)
        let displayGeometry = screen.map(NotchStatusDisplayGeometry.init(screen:))
            ?? NotchStatusDisplayGeometry(screenFrame: p.frame)
        let rootView = OnboardingIntroRootView(frame: contentFrame)
        rootView.autoresizingMask = [.width, .height]
        // Laid out as a window from the start, as the Workspace's content is.
        rootView.chromeModel.isDetached = true

        let container = BoardRevealContainerView(
            frame: contentFrame,
            contentView: rootView,
            displayGeometry: displayGeometry,
            startsLoading: false
        )
        container.autoresizingMask = [.width, .height]
        // Laid out once, now, at the size it detaches to.
        container.holdContentSize(p.detachTarget(fallbackScreen: screen).size)

        p.contentView = container
        p.orderFrontRegardless()
        p.makeKey()
        panel = p
        revealContainer = container
        self.rootView = rootView
        return (rootView, container, true)
    }

    func skip() {
        guard OnboardingIntroPolicy.completionPlan(
            revealCompleted: false,
            skipRequested: true,
            timelineComplete: false,
            isCompleting: cinematicHandoffInProgress
        ).performsHandoff else { return }
        completeCinematic()
    }

    private func startTimeline() {
        startedAt = CACurrentMediaTime()
        timelineTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        timelineTimer = timer
        tick()
    }

    private func tick() {
        guard let startedAt else { return }
        let frame = OnboardingIntroTimeline.frame(at: CACurrentMediaTime() - startedAt)
        lastPromptText = frame.text
        rootView?.timelineFrame = frame
        if OnboardingIntroPolicy.completionPlan(
            revealCompleted: true,
            skipRequested: false,
            timelineComplete: frame.isComplete,
            isCompleting: cinematicHandoffInProgress
        ).performsHandoff {
            completeCinematic()
        }
    }

    private func completeCinematic() {
        guard !cinematicHandoffInProgress else { return }
        cinematicHandoffInProgress = true
        timelineTimer?.invalidate()
        timelineTimer = nil
        removeSkipMonitors()

        let completion = cinematicCompletion
        cinematicCompletion = nil
        completion?()
    }

    private func installSkipMonitors() {
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            DispatchQueue.main.async { self?.skip() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            DispatchQueue.main.async { self?.skip() }
            return event
        }
    }

    private func removeSkipMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private static func currentMouseScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            NSMouseInRect(NSEvent.mouseLocation, screen.frame, false)
        }
    }
}

final class OnboardingIntroRootView: NSView {
    var layoutFrame: NSRect = .zero {
        didSet {
            applyLayout(to: currentContentView)
            needsLayout = true
        }
    }

    var timelineFrame = OnboardingIntroTimeline.frame(at: 0) {
        didSet {
            cinematicView?.timelineFrame = timelineFrame
        }
    }

    private weak var cinematicView: OnboardingIntroCinematicView?
    private var currentContentView: NSView?
    private var contentTransitionInProgress = false
    private var pendingContentReplacement: (view: NSView, policy: OnboardingPromptTransitionPolicy)?
    private var runtimeModel: OnboardingIntroRuntimeSurfaceModel?
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private let skipModel = OnboardingSkipButtonModel()
    private let skipHost: NSHostingView<OnboardingSkipButton>
    /// RR-583: the detached window's buttons and drag bar.
    let chromeModel = DetachedWindowChromeModel()
    private let chromeHost: NSHostingView<DetachedWindowChrome>

    /// Where step content lays out: `layoutFrame` when one is given, else
    /// the whole view, which is the surface filling the window.
    private var surfaceFrame: NSRect {
        layoutFrame.isEmpty ? bounds : layoutFrame
    }

    override var isFlipped: Bool { true }

    /// RR-514: the corner Skip button is offered on this step.
    var showsSkipButton: Bool {
        skipModel.action != nil
    }

    override init(frame frameRect: NSRect) {
        skipHost = NSHostingView(rootView: OnboardingSkipButton(model: skipModel))
        chromeHost = NSHostingView(rootView: DetachedWindowChrome(model: chromeModel))
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setAccessibilityElement(true)
        setAccessibilityLabel("Relay Runner setup is getting started")
        chromeHost.safeAreaRegions = []
        addSubview(chromeHost)
        addSubview(skipHost)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func showCinematic() {
        let view = OnboardingIntroCinematicView(frame: bounds)
        view.autoresizingMask = [.width, .height]
        view.layoutFrame = surfaceFrame
        view.timelineFrame = timelineFrame
        cinematicView = view
        runtimeModel = nil
        setSkipAction(nil)
        replaceContent(with: view, policy: .immediate)
    }

    func showPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                              transitionFrom: String,
                              action: @escaping () -> Void,
                              skipAction: (() -> Void)? = nil,
                              managedActions: OnboardingPermissionManagedActions? = nil) {
        runtimeModel = nil
        setSkipAction(skipAction)
        showPrompt(
            phase: .permission,
            title: presentation.prompt,
            transitionFrom: transitionFrom,
            content: AnyView(
                OnboardingIntroPermissionControlsView(
                    presentation: presentation,
                    action: action,
                    managedActions: managedActions
                )
            )
        )
    }

    func showAgentChoicePrompt(selectedProvider: GeneralConfig.AgentProvider,
                               transitionFrom: String,
                               codexAction: @escaping () -> Void,
                               claudeAction: @escaping () -> Void) {
        runtimeModel = nil
        setSkipAction(nil)
        showPrompt(
            phase: .agentChoice,
            title: OnboardingIntroPromptCopy.agentChoice,
            transitionFrom: transitionFrom,
            content: AnyView(
                OnboardingIntroAgentChoicePromptView(
                    selectedProvider: selectedProvider,
                    codexAction: codexAction,
                    claudeAction: claudeAction
                )
            )
        )
    }

    func showTrueWhisperPrompt(selected: OnboardingResumeState.TrueWhisperAnswer?,
                               transitionFrom: String,
                               useAction: @escaping () -> Void,
                               notNowAction: @escaping () -> Void) {
        runtimeModel = nil
        setSkipAction(nil)
        showPrompt(
            phase: .trueWhisper,
            title: OnboardingIntroPromptCopy.trueWhisper,
            transitionFrom: transitionFrom,
            content: AnyView(
                OnboardingIntroTrueWhisperPromptView(
                    selected: selected,
                    useAction: useAction,
                    notNowAction: notNowAction
                )
            )
        )
    }

    func showLipCalibrationPrompt(_ calibration: LipCalibration,
                                  transitionFrom: String,
                                  calibrateAction: @escaping () -> Void,
                                  moveOnAction: @escaping () -> Void) {
        runtimeModel = nil
        setSkipAction(nil)
        showPrompt(
            phase: .lipCalibration,
            title: OnboardingIntroPromptCopy.lipCalibration,
            transitionFrom: transitionFrom,
            content: AnyView(
                OnboardingIntroLipCalibrationPromptView(
                    calibration: calibration,
                    calibrateAction: calibrateAction,
                    moveOnAction: moveOnAction
                )
            )
        )
    }

    func showLipCalibrationScreen(_ recorder: LipCalibrationRecorder, finishLaterAction: @escaping () -> Void) {
        runtimeModel = nil
        setSkipAction(nil)
        showHostedSurface(
            AnyView(LipCalibrationScreen(
                recorder: recorder,
                footerPadding: EdgeInsets(top: 8, leading: 46, bottom: 36, trailing: 46),
                onFinishLater: finishLaterAction
            )),
            policy: OnboardingPromptPhase.lipCalibration.transitionPolicy
        )
    }

    func showLipCalibrationDone(transitionFrom: String, continueAction: @escaping () -> Void) {
        runtimeModel = nil
        setSkipAction(nil)
        showPrompt(
            phase: .lipCalibration,
            title: OnboardingIntroPromptCopy.lipCalibrationDone,
            transitionFrom: transitionFrom,
            content: AnyView(
                OnboardingIntroLipCalibrationControlsView(
                    step: .done,
                    primaryAction: continueAction,
                    skipAction: nil
                )
            )
        )
    }

    func showRuntimePrompt(_ presentation: OnboardingRuntimePromptPresentation,
                           transitionFrom: String,
                           retryAction: @escaping () -> Void,
                           finishLaterAction: (() -> Void)? = nil) {
        setSkipAction(nil)
        let model: OnboardingIntroRuntimeSurfaceModel
        if let runtimeModel {
            model = runtimeModel
            model.retryAction = retryAction
            model.finishLaterAction = finishLaterAction
            if model.presentation != presentation {
                withAnimation(OnboardingFlowMotion.contentAnimation(reduceMotion: reduceMotion)) {
                    model.presentation = presentation
                }
            }
        } else {
            model = OnboardingIntroRuntimeSurfaceModel(
                presentation: presentation,
                retryAction: retryAction
            )
            model.finishLaterAction = finishLaterAction
            runtimeModel = model
        }
        showPrompt(
            phase: .runtime,
            title: OnboardingIntroPromptCopy.runtime(presentation),
            transitionFrom: transitionFrom,
            content: AnyView(OnboardingIntroRuntimePromptView(model: model))
        )
    }

    func showAgentLoginPrompt(_ presentation: OnboardingAgentLoginPromptPresentation,
                              transitionFrom: String,
                              continueAction: (() -> Void)?,
                              signInAction: @escaping () -> Void,
                              continueWithoutSignInAction: (() -> Void)? = nil) {
        runtimeModel = nil
        setSkipAction(nil)
        showPrompt(
            phase: .agentLogin,
            title: OnboardingIntroPromptCopy.agentLogin(presentation),
            transitionFrom: transitionFrom,
            content: AnyView(
                OnboardingIntroAgentLoginPromptView(
                    presentation: presentation,
                    signInAction: signInAction,
                    continueAction: continueAction,
                    finishLaterAction: continueWithoutSignInAction
                )
            )
        )
    }

    func showAgentLoginTerminal(_ login: any ProviderLoginRunning,
                                title: String,
                                transitionFrom: String,
                                cancelAction: @escaping () -> Void) {
        runtimeModel = nil
        setSkipAction(nil)
        showPrompt(
            phase: .agentLogin,
            title: title,
            transitionFrom: transitionFrom,
            content: AnyView(
                OnboardingIntroAgentLoginTerminalView(login: login, cancelAction: cancelAction)
            )
        )
    }

    func showWorkspacePrompt(currentPath: String,
                             transitionFrom: String,
                             continueAction: @escaping () -> Void,
                             browseAction: @escaping () -> Void) {
        runtimeModel = nil
        setSkipAction(nil)
        showPrompt(
            phase: .workspace,
            title: OnboardingIntroPromptCopy.workspace,
            transitionFrom: transitionFrom,
            content: AnyView(
                OnboardingIntroWorkspacePromptView(
                    currentPath: currentPath,
                    continueAction: continueAction,
                    browseAction: browseAction
                )
            )
        )
    }

    func showTutorial(_ presentation: OnboardingTutorialPresentation,
                      retryAction: @escaping () -> Void,
                      recordingActions: OnboardingTutorialRecordingActions? = nil,
                      skipAction: (() -> Void)? = nil) {
        runtimeModel = nil
        setSkipAction(skipAction)
        showHostedSurface(
            AnyView(
                OnboardingTutorialView(
                    presentation: presentation,
                    retryAction: retryAction,
                    recordingActions: recordingActions
                )
            ),
            policy: OnboardingPromptPhase.tutorial.transitionPolicy
        )
    }

    private func showHostedSurface(_ content: AnyView, policy: OnboardingPromptTransitionPolicy) {
        let view = OnboardingIntroHostedSurfaceView(frame: bounds, rootView: content)
        view.autoresizingMask = [.width, .height]
        view.layoutFrame = surfaceFrame
        cinematicView = nil
        replaceContent(with: view, policy: policy)
    }

    func stopAnimations() {
        cinematicView?.stopAnimations()
    }

    override func layout() {
        super.layout()
        currentContentView?.frame = bounds
        applyLayout(to: currentContentView)
        layoutSkipButton()
    }

    private func setSkipAction(_ action: (() -> Void)?) {
        skipModel.action = action
        keepSkipButtonOnTop()
    }

    /// Pinned to the bottom-right corner of the revealed surface.
    private func layoutSkipButton() {
        let surface = surfaceFrame
        let size = OnboardingSkipButton.hostSize
        let inset = OnboardingSkipButton.cornerInset
        skipHost.frame = NSRect(
            x: surface.maxX - size.width - inset,
            y: surface.maxY - size.height - inset,
            width: size.width,
            height: size.height
        )
    }

    /// Step content is added as it arrives, so the window chrome and the
    /// button are raised above it.
    private func keepSkipButtonOnTop() {
        guard subviews.suffix(2) != [chromeHost, skipHost] else { return }
        addSubview(chromeHost, positioned: .above, relativeTo: nil)
        addSubview(skipHost, positioned: .above, relativeTo: nil)
        layoutSkipButton()
    }

    private func layoutChrome() {
        chromeHost.frame = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: DetachedWindowChrome.height)
    }

    private func showPrompt(
        phase: OnboardingPromptPhase,
        title: String,
        transitionFrom: String,
        content: AnyView,
        completion: (() -> Void)? = nil
    ) {
        cinematicView = nil
        if let promptView = currentContentView as? OnboardingIntroPromptSurfaceView {
            promptView.update(title: title, content: content, completion: completion)
            return
        }

        // After a screen with a title of its own, such as the calibration, the
        // whole page changes and brings the new title with it.
        let replacesPage = currentContentView is OnboardingIntroHostedSurfaceView
        let view = OnboardingIntroPromptSurfaceView(
            frame: bounds,
            title: title,
            transitionFrom: replacesPage ? title : transitionFrom,
            content: content,
            completion: completion
        )
        view.autoresizingMask = [.width, .height]
        view.layoutFrame = surfaceFrame
        replaceContent(with: view, policy: replacesPage ? phase.transitionPolicy : .immediate)
    }

    func replaceContent(with view: NSView, policy: OnboardingPromptTransitionPolicy) {
        if contentTransitionInProgress {
            pendingContentReplacement = (view, policy)
            return
        }

        let oldView = currentContentView
        view.frame = bounds
        oldView.flatMap { $0 as? OnboardingIntroCinematicView }?.stopAnimations()

        guard policy == .fadeBlur, let oldView else {
            oldView?.removeFromSuperview()
            currentContentView = view
            view.alphaValue = 1
            addSubview(view)
            keepSkipButtonOnTop()
            applyLayout(to: view)
            view.layoutSubtreeIfNeeded()
            return
        }

        // The outgoing page blurs, fades, and contracts; the incoming page then
        // sharpens, fades in, and expands. Reduce Motion keeps only the fades.
        contentTransitionInProgress = true
        view.alphaValue = 0
        let style = OnboardingPostTitleTransition.contentStyle
        RelayLayerMotion.animateOut(oldView, style: style, hidesWhenDone: false) { [weak self, weak oldView] in
            guard let self else { return }
            oldView?.removeFromSuperview()
            self.currentContentView = view
            self.addSubview(view)
            self.keepSkipButtonOnTop()
            self.applyLayout(to: view)
            view.layoutSubtreeIfNeeded()

            // The outgoing page has gone; rest a beat before the next arrives.
            RelayLayerMotion.animateIn(view, style: style, delay: RelayMotion.replacementGap) { [weak self, weak view] in
                if let view {
                    removeRelayMotionBlur(from: view)
                }
                self?.finishContentTransition()
            }
        }
    }

    private func finishContentTransition() {
        contentTransitionInProgress = false
        guard let pendingContentReplacement else { return }
        self.pendingContentReplacement = nil
        replaceContent(
            with: pendingContentReplacement.view,
            policy: pendingContentReplacement.policy
        )
    }

    private func applyLayout(to view: NSView?) {
        layoutSkipButton()
        layoutChrome()
        let surface = surfaceFrame
        if let view = view as? OnboardingIntroCinematicView {
            view.layoutFrame = surface
        } else if let view = view as? OnboardingIntroPromptSurfaceView {
            view.layoutFrame = surface
        } else if let view = view as? OnboardingIntroHostedSurfaceView {
            view.layoutFrame = surface
        }
    }
}

/// Drops the motion kit's blur filter once an entrance settles so large,
/// continuously animating onboarding surfaces do not render through Core
/// Image at rest.
private func removeRelayMotionBlur(from view: NSView) {
    view.layer?.filters = view.layer?.filters?.filter {
        ($0 as? CIFilter)?.name != RelayLayerMotion.blurFilterName
    }
}

/// A still image of a view's current content, used to animate controls out
/// after the live view has already been hidden and reused.
private func relayMotionSnapshotLayer(of view: NSView) -> CALayer? {
    guard view.window != nil, !view.bounds.isEmpty,
          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let image = rep.cgImage else { return nil }
    let layer = CALayer()
    layer.contents = image
    layer.contentsGravity = .resize
    layer.contentsScale = view.window?.backingScaleFactor ?? 2
    return layer
}

private final class OnboardingIntroCinematicView: NSView {
    var layoutFrame: NSRect = .zero {
        didSet { layoutSubtreeIfNeeded() }
    }

    var timelineFrame = OnboardingIntroTimeline.frame(at: 0) {
        didSet {
            textView.timelineFrame = timelineFrame
            particleHost.update(progress: timelineFrame.dotFieldProgress,
                                opacity: timelineFrame.dotFieldOpacity)
        }
    }

    private let particleClipView = NSView(frame: .zero)
    private let particleHost = OnboardingIntroParticleHostView(frame: .zero)
    private let textView = OnboardingIntroTextView(frame: .zero)

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        particleClipView.wantsLayer = true
        particleClipView.layer?.backgroundColor = NSColor.clear.cgColor
        particleClipView.layer?.masksToBounds = true
        particleHost.autoresizingMask = []
        textView.frame = bounds
        textView.autoresizingMask = [.width, .height]
        particleClipView.addSubview(particleHost)
        addSubview(particleClipView)
        addSubview(textView)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func stopAnimations() {
        particleHost.stop()
    }

    override func layout() {
        super.layout()
        particleClipView.frame = layoutFrame
        particleHost.frame = particleClipView.bounds
        particleHost.layoutSubtreeIfNeeded()
        textView.frame = bounds
        textView.layoutFrame = layoutFrame
    }
}

private final class OnboardingIntroParticleHostView: NSView {
    private let renderer = ParticleFieldRenderer()
    private var attached = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        alphaValue = 0
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layoutRenderer()
    }

    override func layout() {
        super.layout()
        layoutRenderer()
    }

    func update(progress _: CGFloat, opacity: CGFloat) {
        let clampedOpacity = min(max(opacity, 0), 1)
        alphaValue = clampedOpacity
        guard clampedOpacity > 0 else {
            renderer.setIntensity(0)
            renderer.transition(to: nil)
            return
        }
        ensureAttached()
        renderer.setIntensity(Double(clampedOpacity))
        renderer.transition(to: .tts)
    }

    func stop() {
        renderer.transition(to: nil)
    }

    private func ensureAttached() {
        guard !attached else { return }
        renderer.attach(to: self)
        attached = true
    }

    private func layoutRenderer() {
        ensureAttached()
        renderer.layoutInBounds(bounds, backingScale: window?.screen?.backingScaleFactor)
    }
}

private final class OnboardingIntroPromptSurfaceView: NSView {
    var layoutFrame: NSRect = .zero {
        didSet { needsLayout = true }
    }

    private let textView = OnboardingIntroTextView(frame: .zero)
    private let hostingView = NSHostingView(rootView: AnyView(EmptyView()))
    private var transitionSource: String
    private var transitionTarget: String
    private let reduceMotion: Bool
    private var transitionTimer: Timer?
    private var transitionStartedAt: CFTimeInterval?
    private var transitionCompletion: (() -> Void)?
    private var transitionQueue: OnboardingPromptTransitionQueue
    private var pendingCompletion: (() -> Void)?
    private var controlsVisible = false
    private var controlsLeaving = false

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect,
         title: String,
         transitionFrom: String,
         content: AnyView,
         completion: (() -> Void)? = nil) {
        transitionSource = transitionFrom
        transitionTarget = title
        transitionCompletion = completion
        transitionQueue = OnboardingPromptTransitionQueue(activeTarget: title)
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        textView.frame = bounds
        textView.autoresizingMask = [.width, .height]
        textView.reservePhrases = [transitionFrom, title]
        textView.timelineFrame = OnboardingPromptTransitionTimeline.presentationFrame(
            from: transitionFrom,
            to: title,
            at: 0,
            reduceMotion: reduceMotion
        )
        textView.setAccessibilityLabel(String(OnboardingPromptTransitionTimeline.phrase(from: title)))
        addSubview(textView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.alphaValue = 0
        hostingView.isHidden = true
        hostingView.rootView = content
        addSubview(hostingView)
    }

    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        transitionTimer?.invalidate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        startTransitionIfNeeded()
    }

    override func layout() {
        super.layout()
        textView.frame = bounds
        textView.layoutFrame = layoutFrame
        hostingView.frame = layoutFrame
    }

    func update(title: String, content: AnyView, completion: (() -> Void)? = nil) {
        if transitionTimer == nil,
           OnboardingPromptTransitionTimeline.phrase(from: textView.timelineFrame.text)
               != OnboardingPromptTransitionTimeline.phrase(from: title) {
            dismissControls()
        }
        hostingView.rootView = content
        textView.setAccessibilityLabel(String(OnboardingPromptTransitionTimeline.phrase(from: title)))
        if transitionTarget == title, transitionTimer != nil {
            transitionQueue.request(title)
            pendingCompletion = nil
            transitionCompletion = completion ?? transitionCompletion
            return
        }
        if transitionTimer != nil {
            transitionQueue.request(title)
            pendingCompletion = completion
            return
        }

        let source = textView.timelineFrame.text
        guard OnboardingPromptTransitionTimeline.phrase(from: source)
                != OnboardingPromptTransitionTimeline.phrase(from: title) else {
            transitionSource = title
            transitionTarget = title
            transitionQueue = OnboardingPromptTransitionQueue(activeTarget: title)
            textView.reservePhrases = [title]
            textView.timelineFrame = OnboardingPromptTransitionTimeline.presentationFrame(
                from: title,
                to: title,
                at: 0,
                reduceMotion: reduceMotion
            )
            showControls()
            completion?()
            return
        }

        transitionTimer?.invalidate()
        transitionTimer = nil
        self.transitionStartedAt = nil
        transitionSource = source
        transitionTarget = title
        transitionQueue = OnboardingPromptTransitionQueue(activeTarget: title)
        transitionCompletion = completion
        textView.reservePhrases = [source, title]
        textView.timelineFrame = OnboardingPromptTransitionTimeline.presentationFrame(
            from: source,
            to: title,
            at: 0,
            reduceMotion: reduceMotion
        )
        controlsVisible = false
        hostingView.alphaValue = 0
        hostingView.isHidden = true
        startTransitionIfNeeded()
    }

    private func startTransitionIfNeeded() {
        guard transitionTimer == nil, transitionStartedAt == nil else { return }
        let duration = OnboardingPromptTransitionTimeline.duration(
            from: transitionSource,
            to: transitionTarget
        )
        transitionStartedAt = CACurrentMediaTime()
        if reduceMotion || duration <= 0 {
            textView.timelineFrame = OnboardingPromptTransitionTimeline.presentationFrame(
                from: transitionSource,
                to: transitionTarget,
                at: duration,
                reduceMotion: reduceMotion
            )
            showControls()
            transitionStartedAt = nil
            let completion = transitionCompletion
            transitionCompletion = nil
            completion?()
            return
        }

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tickTransition()
        }
        RunLoop.main.add(timer, forMode: .common)
        transitionTimer = timer
        tickTransition()
    }

    private func tickTransition() {
        guard let transitionStartedAt else { return }
        let elapsed = CACurrentMediaTime() - transitionStartedAt
        let frame = OnboardingPromptTransitionTimeline.presentationFrame(
            from: transitionSource,
            to: transitionTarget,
            at: elapsed,
            reduceMotion: reduceMotion
        )
        textView.timelineFrame = frame
        guard frame.isComplete else { return }
        transitionTimer?.invalidate()
        transitionTimer = nil
        self.transitionStartedAt = nil
        if let pending = transitionQueue.beginPendingTransition() {
            let pendingCompletion = self.pendingCompletion
            self.pendingCompletion = nil
            transitionSource = pending.source
            transitionTarget = pending.target
            transitionCompletion = pendingCompletion
            textView.reservePhrases = [pending.source, pending.target]
            startTransitionIfNeeded()
            return
        }
        showControls()
        let completion = transitionCompletion
        transitionCompletion = nil
        completion?()
    }

    private func showControls() {
        guard !controlsVisible else {
            // A delayed reveal is already waiting on the outgoing controls.
            guard !controlsLeaving else { return }
            hostingView.isHidden = false
            hostingView.alphaValue = 1
            return
        }
        controlsVisible = true
        // Wait for the previous step's controls to finish leaving first.
        RelayLayerMotion.animateIn(
            hostingView,
            style: .element,
            duration: OnboardingFlowMotion.controlsRevealDuration,
            delay: controlsLeaving ? RelayMotion.replacementDelay : 0
        ) { [weak self] in
            guard let self, self.controlsVisible else { return }
            removeRelayMotionBlur(from: self.hostingView)
        }
    }

    /// Lets the current controls blur, fade, and contract away from a still copy
    /// while the live hosting view is hidden immediately for the next step.
    private func dismissControls() {
        guard controlsVisible, !hostingView.isHidden, hostingView.alphaValue > 0.01,
              let snapshot = relayMotionSnapshotLayer(of: hostingView) else { return }
        let holder = NSView(frame: hostingView.frame)
        // Assigning the layer first makes the holder layer-hosting.
        holder.layer = snapshot
        holder.wantsLayer = true
        addSubview(holder, positioned: .above, relativeTo: hostingView)
        controlsVisible = false
        controlsLeaving = true
        hostingView.alphaValue = 0
        hostingView.isHidden = true
        RelayLayerMotion.animateOut(holder, style: .element, hidesWhenDone: false) { [weak self, weak holder] in
            holder?.removeFromSuperview()
            self?.controlsLeaving = false
        }
    }
}

private final class OnboardingIntroHostedSurfaceView: NSView {
    var layoutFrame: NSRect = .zero {
        didSet { needsLayout = true }
    }

    private let hostingView: NSHostingView<AnyView>

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect, rootView: AnyView) {
        hostingView = NSHostingView(rootView: rootView)
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(hostingView)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        hostingView.frame = layoutFrame
    }
}

@Observable
private final class OnboardingIntroRuntimeSurfaceModel {
    var presentation: OnboardingRuntimePromptPresentation
    @ObservationIgnored var retryAction: () -> Void
    @ObservationIgnored var finishLaterAction: (() -> Void)?

    init(presentation: OnboardingRuntimePromptPresentation,
         retryAction: @escaping () -> Void) {
        self.presentation = presentation
        self.retryAction = retryAction
    }
}

struct OnboardingIntroAgentChoicePromptView: View {
    let selectedProvider: GeneralConfig.AgentProvider
    let codexAction: () -> Void
    let claudeAction: () -> Void

    /// RR-572: choosing is the consent to install the agent's command line
    /// tool, so the step says so before anything is fetched.
    static let installNote = "If this Mac doesn't have it yet, Relay Runner downloads and installs the one you choose."

    var body: some View {
        OnboardingIntroPromptContentLayout {
            VStack(spacing: 24) {
                HStack(spacing: 18) {
                    OnboardingIntroWhiteActionButton(
                        title: "Codex",
                        accessibilityLabel: providerAccessibilityLabel(.codex),
                        action: codexAction
                    )
                    OnboardingIntroWhiteActionButton(
                        title: "Claude",
                        accessibilityLabel: providerAccessibilityLabel(.claude),
                        action: claudeAction
                    )
                }
                Text(Self.installNote)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: OnboardingPermissionTreatment.supportingMaxWidth)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func providerAccessibilityLabel(_ provider: GeneralConfig.AgentProvider) -> String {
        selectedProvider == provider
            ? "\(provider.displayName), currently selected"
            : provider.displayName
    }
}

/// RR-661: use TrueWhisper or not.
struct OnboardingIntroTrueWhisperPromptView: View {
    let selected: OnboardingResumeState.TrueWhisperAnswer?
    let useAction: () -> Void
    let notNowAction: () -> Void

    static let detail = "Speak, or mouth your words without making a sound. "
        + "Relay listens and reads your lips through the camera."

    var body: some View {
        OnboardingIntroPromptContentLayout {
            VStack(spacing: 24) {
                Text(Self.detail)
                    .font(AppTypography.font(.body))
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: OnboardingPermissionTreatment.supportingMaxWidth)
                HStack(spacing: 18) {
                    button("Use TrueWhisper", answer: .use, action: useAction)
                    button("Not now", answer: .notNow, action: notNowAction)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Both answers look the same until one is selected.
    private func button(
        _ title: String,
        answer: OnboardingResumeState.TrueWhisperAnswer,
        action: @escaping () -> Void
    ) -> some View {
        OnboardingIntroWhiteActionButton(
            title: title,
            accessibilityLabel: selected == answer ? "\(title), currently selected" : title,
            prominence: selected == nil || selected == answer ? .primary : .secondary,
            action: action
        )
    }
}

/// RR-666: what the lip calibration step says and offers below its title.
struct OnboardingLipCalibrationStep: Equatable {
    var detail: String
    var button: String
    /// The button records sentences, and Skip stands below it.
    var records = true

    static let done = OnboardingLipCalibrationStep(
        detail: "Your lip reader trains in the background and only switches on if it reads you better.\n"
            + "The result will be in Settings.",
        button: "Continue", records: false)
}

extension OnboardingLipCalibrationStep {
    /// Running onboarding again, or coming back to the step, finds the
    /// calibration there is.
    init(state: LipCalibration.State, total: Int, isModelInstalled: Bool) {
        switch state {
        case .unknown, .unavailable, .notCalibrated:
            let sentences = total > 0 ? "\(total) short sentences" : "short sentences"
            self.init(
                detail: "Mouth \(sentences), about five minutes, to make lip reading more accurate for you.\n"
                    + "You can also do this later in Settings.",
                button: "Calibrate")
        case .partlyRecorded(let recorded):
            self.init(
                detail: "\(recorded) of \(total) sentences recorded.\nYou can also carry on later in Settings.",
                button: "Carry on")
        case .waitingForModel, .waitingForLipReading, .training:
            self = .done
            detail = "All \(total) sentences are recorded. Your lip reader trains in the background.\n"
                + "The result will be in Settings."
        case .trainingFailed:
            self.init(
                detail: "The training failed. Your sentences are kept.\nYou can try it again in Settings.",
                button: "Continue", records: false)
        case .calibrated(let outcome):
            self.init(
                detail: LipCalibrationRowPresentation.result(outcome, isModelInstalled: isModelInstalled)
                    + "\nYou can also do this later in Settings.",
                button: "Calibrate again")
        }
    }
}

struct OnboardingIntroLipCalibrationPromptView: View {
    let calibration: LipCalibration
    let calibrateAction: () -> Void
    let moveOnAction: () -> Void

    var body: some View {
        let step = OnboardingLipCalibrationStep(
            state: calibration.state,
            total: calibration.sentences.count,
            isModelInstalled: calibration.environment.isModelInstalled()
        )
        OnboardingIntroLipCalibrationControlsView(
            step: step,
            primaryAction: step.records ? calibrateAction : moveOnAction,
            skipAction: step.records ? moveOnAction : nil
        )
    }
}

struct OnboardingIntroLipCalibrationControlsView: View {
    /// Wide enough for the design's longest line.
    static let detailMaxWidth: CGFloat = 700
    let step: OnboardingLipCalibrationStep
    let primaryAction: () -> Void
    let skipAction: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OnboardingIntroPromptContentLayout {
            VStack(spacing: 24) {
                RelaySwap(step.detail, style: .text, alignment: .center) { detail in
                    Text(detail)
                        .font(AppTypography.font(.body))
                        .foregroundStyle(.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: Self.detailMaxWidth)
                }
                VStack(spacing: 16) {
                    OnboardingIntroWhiteActionButton(title: step.button, action: primaryAction)
                        .keyboardShortcut(.defaultAction)
                    if let skipAction {
                        Button("Skip", action: skipAction)
                            .buttonStyle(.graphicalPress)
                            .font(AppTypography.font(.body))
                            .foregroundStyle(.white.opacity(0.72))
                            .accessibilityLabel("Skip lip calibration")
                            .transition(.relayElement)
                    }
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: step)
        }
        .accessibilityElement(children: .contain)
    }
}

private enum OnboardingRuntimeVisualPhase: Equatable {
    case idle
    case indeterminate
    case determinate
    case succeeded
    case failed

    init(status: RelaySetupInstaller.Status) {
        switch status {
        case .idle:
            self = .idle
        case .running(_, nil):
            self = .indeterminate
        case .running(_, .some):
            self = .determinate
        case .succeeded:
            self = .succeeded
        case .failed:
            self = .failed
        }
    }
}

enum OnboardingRuntimeAccessibility {
    static func label(for presentation: OnboardingRuntimePromptPresentation) -> String {
        switch presentation.status {
        case .idle, .running:
            return "\(presentation.provider.displayName) setup in progress"
        case .succeeded:
            return "\(presentation.provider.displayName) setup complete"
        case .failed:
            return "\(presentation.provider.displayName) setup failed"
        }
    }

    static func value(for status: RelaySetupInstaller.Status) -> String {
        switch status {
        case .idle, .running(_, nil):
            return "In progress"
        case .running(_, let progress?):
            return "\(Int((progress * 100).rounded())) percent, in progress"
        case .succeeded:
            return "Complete"
        case .failed(let message):
            return message
        }
    }
}

enum OnboardingSetupActivityIndicatorStyle {
    static let controlSize: ControlSize = .small
}

struct OnboardingRuntimeProgressView: View {
    let progress: Double?
    let reduceMotion: Bool

    var body: some View {
        if let progress {
            HStack(spacing: 10) {
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.graphical)
                    .animation(
                        reduceMotion ? nil : OnboardingFlowMotion.contentAnimation,
                        value: progress
                    )
                ongoingActivityIndicator
            }
            .frame(maxWidth: 360)
            .transition(.relayReplacing(.element))
        } else {
            ongoingActivityIndicator
                .transition(.relayReplacing(.element))
        }
    }

    @ViewBuilder
    private var ongoingActivityIndicator: some View {
        if reduceMotion {
            LucideImage(.ellipsis, size: 16)
                .foregroundStyle(.white.opacity(0.72))
                .accessibilityHidden(true)
        } else {
            ProgressView()
                .controlSize(OnboardingSetupActivityIndicatorStyle.controlSize)
                .accessibilityHidden(true)
        }
    }
}

private struct OnboardingIntroRuntimePromptView: View {
    let model: OnboardingIntroRuntimeSurfaceModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var presentation: OnboardingRuntimePromptPresentation {
        model.presentation
    }

    var body: some View {
        OnboardingIntroPromptContentLayout {
            VStack(spacing: 24) {
                if showsDownloads {
                    OnboardingSetupDownloadsView(overview: presentation.downloads, reduceMotion: reduceMotion)
                        .transition(.relayElement)
                }
                runtimeStatus

                if showsRetry {
                    VStack(spacing: 24) {
                        OnboardingIntroWhiteActionButton(
                            title: "Try again",
                            accessibilityLabel: "Try \(presentation.provider.displayName) setup again",
                            action: model.retryAction
                        )
                        if let finishLater = model.finishLaterAction {
                            OnboardingFinishLaterButton(action: finishLater)
                        }
                    }
                    .transition(.relayElement)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var runningProgress: Double? {
        if case .running(_, let progress) = presentation.status { return progress }
        return nil
    }

    private var runtimeStatus: some View {
        ZStack {
            switch presentation.status {
            case .idle, .running:
                // One branch, so starting the install keeps the same spinner.
                OnboardingRuntimeProgressView(progress: runningProgress, reduceMotion: reduceMotion)
                    .transition(.relayReplacing(.element))
            case .succeeded:
                LucideImage(.circleCheck, size: 23)
                    .foregroundStyle(.white.opacity(0.82))
                    .transition(.relayReplacing(.element))
                    .accessibilityLabel("Setup complete")
            case .failed(let errorMessage):
                RelaySwap(errorMessage, style: .text, alignment: .center) { errorMessage in
                    Text(errorMessage)
                        .font(AppTypography.font(.body))
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: OnboardingPermissionTreatment.supportingMaxWidth)
                }
                .transition(.relayReplacing(.text))
            }
        }
        .frame(minHeight: 24)
        .animation(
            OnboardingFlowMotion.contentAnimation(reduceMotion: reduceMotion),
            value: OnboardingRuntimeVisualPhase(status: presentation.status)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(OnboardingRuntimeAccessibility.label(for: presentation))
        .accessibilityValue(OnboardingRuntimeAccessibility.value(for: presentation.status))
    }

    private var showsRetry: Bool {
        if case .failed = presentation.status { return true }
        return false
    }

    private var showsDownloads: Bool {
        guard !presentation.downloads.isEmpty else { return false }
        if case .running = presentation.status { return true }
        return false
    }
}

/// RR-570: a bar for each item setup downloads.
struct OnboardingSetupDownloadsView: View {
    let overview: SetupDownloadOverview
    let reduceMotion: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(overview.rows, id: \.id) { row in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Text(row.title)
                        Spacer(minLength: 12)
                        Text(Self.detail(for: row))
                            .monospacedDigit()
                    }
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.white.opacity(0.72))
                    ProgressView(value: row.fraction, total: 1.0)
                        .progressViewStyle(.graphical)
                        .animation(reduceMotion ? nil : OnboardingFlowMotion.contentAnimation, value: row.fraction)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.title)
                .accessibilityValue(Self.detail(for: row))
            }
        }
        .frame(maxWidth: 360)
    }

    static func detail(for row: SetupDownloadOverview.Row) -> String {
        if row.failed { return "Stopped. Retry it in Settings" }
        return row.done
            ? "Done"
            : "\(RelayDownloadError.size(row.receivedBytes)) of \(RelayDownloadError.size(row.totalBytes))"
    }
}

/// RR-565: closes setup unfinished. The menu bar and notch show Finish
/// setup until every required item is ready.
struct OnboardingFinishLaterButton: View {
    static let title = "Finish later"
    let action: () -> Void

    var body: some View {
        Button(Self.title, action: action)
            .buttonStyle(.graphicalPress)
            .font(AppTypography.font(.body))
            .foregroundStyle(.white.opacity(0.72))
            .notchHint("Finish setup later")
            .accessibilityHint(
                "Closes setup for now. Sessions start once setup is finished; choose Finish setup in the menu bar to continue."
            )
    }
}

struct OnboardingIntroAgentLoginPromptView: View {
    let presentation: OnboardingAgentLoginPromptPresentation
    let signInAction: () -> Void
    /// RR-620: the signed-in step's Continue.
    var continueAction: (() -> Void)? = nil
    var finishLaterAction: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let signInAgainTitle = "Sign in again"

    static let signedInSubtitle = "Continue with this account, or sign in again to use another."

    /// RR-514: the step's one line under the title. A failed attempt puts its
    /// reason here in place of the subtitle; nothing else is shown.
    static func subtitle(for presentation: OnboardingAgentLoginPromptPresentation) -> String? {
        if presentation.signedIn { return signedInSubtitle }
        if presentation.retry, let message = presentation.message {
            return message
        }
        // RR-572: Claude's plans are named so the right account is picked.
        switch presentation.provider {
        case .claude: return "Your browser opens; pick the account with your Pro or Max plan."
        case .codex: return "Your browser opens to sign in with your ChatGPT subscription."
        }
    }

    var body: some View {
        OnboardingIntroPromptContentLayout {
            VStack(spacing: 24) {
                if let subtitle = Self.subtitle(for: presentation) {
                    RelaySwap(subtitle, style: .text, alignment: .center) { subtitle in
                        Text(subtitle)
                            .font(AppTypography.font(.body))
                            .foregroundStyle(.white.opacity(0.68))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: OnboardingPermissionTreatment.supportingMaxWidth)
                    }
                    .transition(.relayText)
                }

                ZStack {
                    if presentation.signedIn {
                        VStack(spacing: 24) {
                            if let continueAction {
                                OnboardingIntroWhiteActionButton(title: "Continue", action: continueAction)
                            }
                            Button(Self.signInAgainTitle, action: signInAction)
                                .buttonStyle(.graphicalPress)
                                .font(AppTypography.font(.body))
                                .foregroundStyle(.white.opacity(0.72))
                                .accessibilityHint("Signs in to \(presentation.provider.displayName) again")
                        }
                        .transition(.relayReplacing(.element))
                    } else {
                        VStack(spacing: 24) {
                            OnboardingIntroWhiteActionButton(
                                title: presentation.retry ? "Try again" : "Sign in",
                                accessibilityLabel: presentation.retry
                                    ? "Try signing in to \(presentation.provider.displayName) again"
                                    : OnboardingIntroPromptCopy.signInTitle(presentation.provider),
                                action: signInAction
                            )
                            if let finishLaterAction {
                                OnboardingFinishLaterButton(action: finishLaterAction)
                            }
                        }
                        .transition(.relayReplacing(.element))
                    }
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: presentation)
        }
        .accessibilityElement(children: .contain)
    }
}

/// RR-513: the provider's login command running in Relay Runner's own
/// terminal, with its sign-in link one click away and a way out.
struct OnboardingIntroAgentLoginTerminalView: View {
    static let terminalSize = CGSize(width: 640, height: 260)
    let login: any ProviderLoginRunning
    let cancelAction: () -> Void
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OnboardingIntroPromptContentLayout {
            VStack(spacing: 20) {
                ProviderLoginTerminalRepresentable(terminalView: login.terminalView)
                    .frame(width: Self.terminalSize.width, height: Self.terminalSize.height)
                    .background(
                        RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.columnCornerRadius, style: .continuous)
                            .fill(Color.black.opacity(0.42))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.columnCornerRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12))
                    )
                    .accessibilityLabel("\(login.provider.displayName) sign-in terminal")

                HStack(spacing: 20) {
                    if login.signInURL != nil {
                        OnboardingIntroWhiteActionButton(
                            title: "Open sign-in page",
                            accessibilityLabel: "Open the \(login.provider.displayName) sign-in page",
                            action: login.openSignInURL
                        )
                        Button(copied ? "Link copied" : "Copy link") {
                            login.copySignInURL()
                            copied = true
                        }
                        .buttonStyle(.graphicalPress)
                        .font(AppTypography.font(.body))
                        .foregroundStyle(.white.opacity(0.72))
                        .transition(.relayReplacing(.element))
                    }
                    Button(login.isCancelling ? "Canceling\u{2026}" : "Cancel", action: cancelAction)
                        .buttonStyle(.graphicalPress)
                        .font(AppTypography.font(.body))
                        .foregroundStyle(.white.opacity(0.72))
                        .disabled(login.isCancelling)
                        .accessibilityHint("Stops \(login.provider.displayName) sign-in")
                }
                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: login.signInURL)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct ProviderLoginTerminalRepresentable: NSViewRepresentable {
    let terminalView: NSView

    func makeNSView(context: Context) -> EmbeddedTerminalHostNSView {
        let host = EmbeddedTerminalHostNSView()
        host.install(terminalView)
        return host
    }

    func updateNSView(_ nsView: EmbeddedTerminalHostNSView, context: Context) {
        nsView.install(terminalView)
    }

    static func dismantleNSView(_ nsView: EmbeddedTerminalHostNSView, coordinator: ()) {
        nsView.detach()
    }
}

struct OnboardingIntroWorkspacePromptView: View {
    static let controlHeight: CGFloat = 52 * OnboardingPermissionTreatment.actionScale
    let currentPath: String
    let continueAction: () -> Void
    let browseAction: () -> Void

    var body: some View {
        OnboardingIntroPromptContentLayout {
            VStack(spacing: 28) {
                HStack(spacing: 14) {
                    RelaySwap(currentPath, style: .text, alignment: .leading) { currentPath in
                        Text(currentPath)
                            .font(AppTypography.font(.body))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: 640)
                    .frame(height: Self.controlHeight)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.92))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.white.opacity(0.12))
                    )

                    HStack(spacing: 8) {
                        OnboardingIntroWhiteActionButton(
                            title: "Continue",
                            accessibilityLabel: "Continue with the current workspace folder",
                            action: continueAction
                        )
                        .keyboardShortcut(.defaultAction)

                        OnboardingIntroWhiteActionButton(
                            title: "Browse\u{2026}",
                            accessibilityLabel: "Browse for workspace folder",
                            action: browseAction
                        )
                    }
                }

                Text(OnboardingView.workspaceFolderHelpText)
                    .font(AppTypography.font(.body))
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: OnboardingPermissionTreatment.supportingMaxWidth)
            }
            .padding(.horizontal, 34)
        }
    }
}

struct OnboardingBlinkingTitle: View {
    private let text: String
    private let reduceMotionOverride: Bool?
    @Environment(\.accessibilityReduceMotion) private var environmentReduceMotion

    init(_ text: String, reduceMotion: Bool? = nil) {
        self.text = text
        reduceMotionOverride = reduceMotion
    }

    var body: some View {
        let reduceMotion = reduceMotionOverride ?? environmentReduceMotion
        RelaySwap(text, style: .text, alignment: .center) { text in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                Self.styledText(
                    text,
                    at: context.date.timeIntervalSinceReferenceDate,
                    reduceMotion: reduceMotion
                )
            }
            .font(AppTypography.font(.onboardingHero))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: OnboardingPermissionTreatment.promptMaxWidth)
        .accessibilityLabel(String(OnboardingPromptTransitionTimeline.phrase(from: text)))
        .accessibilityAddTraits(.isHeader)
    }

    static func renderedText(_ text: String, at _: TimeInterval) -> String {
        let phrase = String(OnboardingPromptTransitionTimeline.phrase(from: text))
        return "\(phrase) /"
    }

    static func cursorOpacity(at elapsed: TimeInterval, reduceMotion: Bool = false) -> CGFloat {
        OnboardingCursorBlink.opacity(at: elapsed, reduceMotion: reduceMotion)
    }

    private static func styledText(_ text: String,
                                   at elapsed: TimeInterval,
                                   reduceMotion: Bool) -> Text {
        let phrase = String(OnboardingPromptTransitionTimeline.phrase(from: text))
        return Text("\(phrase) ").foregroundColor(.white)
            + Text("/").foregroundColor(
                .white.opacity(cursorOpacity(at: elapsed, reduceMotion: reduceMotion))
            )
    }
}

private struct OnboardingIntroPermissionControlsView: View {
    let presentation: OnboardingPermissionPromptPresentation
    let action: () -> Void
    var managedActions: OnboardingPermissionManagedActions?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 24) {
                // The subtitle sits directly under the title, above the button.
                if let supportingCopy = presentation.supportingCopy {
                    RelaySwap(supportingCopy, style: .text, alignment: .center) { supportingCopy in
                        Text(supportingCopy)
                            .font(AppTypography.font(.body))
                            .foregroundStyle(.white.opacity(0.68))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: OnboardingPermissionTreatment.supportingMaxWidth)
                    }
                    .transition(.relayText)
                }

                if !presentation.autoAdvances {
                    OnboardingIntroWhiteActionButton(
                        title: presentation.buttonTitle,
                        accessibilityLabel: presentation.buttonTitle,
                        action: action
                    )
                    .keyboardShortcut(.defaultAction)
                    .disabled(!presentation.isButtonEnabled)
                }

                if let managedNotice = presentation.managedNotice, let managedActions {
                    VStack(spacing: 18) {
                        RelaySwap(managedNotice, style: .text, alignment: .center) { notice in
                            Text(notice)
                                .font(AppTypography.font(.body))
                                .foregroundStyle(.white.opacity(0.72))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: OnboardingPermissionTreatment.supportingMaxWidth)
                        }
                        HStack(spacing: 28) {
                            if let copyITRequest = managedActions.copyITRequest {
                                Button(ManagedPermissionRequest.copyTitle, action: copyITRequest)
                                    .accessibilityHint("Copies the bundle ID, code requirement and services for your IT team")
                            }
                            if let continueTitle = presentation.continueTitle {
                                Button(continueTitle, action: managedActions.continueWithout)
                            }
                        }
                        .buttonStyle(.graphicalPress)
                        .font(AppTypography.font(.body))
                        .foregroundStyle(.white.opacity(0.72))
                    }
                    .transition(.relayElement)
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: presentation)
            .frame(maxWidth: .infinity)
            .padding(
                .top,
                OnboardingIntroTextLayout.permissionControlsTop(forHeight: proxy.size.height)
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(presentation.prompt)
    }
}

struct OnboardingIntroWhiteActionButton: View {
    let title: String
    var accessibilityLabel: String?
    var width: CGFloat = OnboardingPermissionTreatment.buttonSize.width
    var prominence: SharedActionButtonProminence = .primary
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    /// The app's primary action, the same white button as everywhere else,
    /// kept at the onboarding step's width.
    var body: some View {
        SharedActionButtonChrome(
            prominence: prominence,
            isEnabled: isEnabled,
            accessibilityLabel: accessibilityLabel ?? title,
            helpText: "",
            palette: prominence == .primary ? .settingsPrimary : .settingsSecondary,
            action: action
        ) {
            RelaySwap(title, style: .text, alignment: .center) { title in
                Text(title)
                    .font(AppTypography.font(.primaryButton))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(minWidth: max(0, width - 2 * SharedActionButtonMetrics.horizontalPadding))
        }
    }
}

@Observable
final class OnboardingSkipButtonModel {
    var action: (() -> Void)?
}

/// RR-514: the text button in onboarding's bottom-right corner. It skips the
/// rest of the current part: past the permissions, or out of the tutorial.
struct OnboardingSkipButton: View {
    static let title = "Skip"
    static let hostSize = CGSize(width: 160, height: 64)
    static let cornerInset: CGFloat = 32
    let model: OnboardingSkipButtonModel
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let action = model.action {
                Button(action: action) {
                    HStack(spacing: SharedActionButtonMetrics.iconSpacing) {
                        Text(Self.title)
                        LucideImage(.arrowRight, size: GraphicalTheme.textS)
                    }
                    .padding(.horizontal, WorkspaceNavigationStyle.horizontalPadding)
                    .padding(.vertical, WorkspaceNavigationStyle.verticalPadding)
                    // The Workspace tabs' hover: the skeleton loader's dots.
                    .background {
                        FluxDotsBackground(
                            cornerRadius: WorkspaceNavigationStyle.cornerRadius,
                            style: .standard,
                            isVisible: isHovered
                        )
                    }
                    .contentShape(
                        RoundedRectangle(cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .continuous)
                    )
                    .animation(RelayMotion.hover, value: isHovered)
                }
                .onHover { isHovered = $0 }
                .buttonStyle(.graphicalPress)
                .font(AppTypography.font(.body))
                .foregroundStyle(.white.opacity(0.72))
                .accessibilityLabel(Self.title)
                .accessibilityHint("Skips the rest of this part of setup. You can finish it later in Settings.")
                .transition(.relayReplacing(.element))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.action != nil)
    }
}

private final class OnboardingIntroTextView: NSView {
    var layoutFrame: NSRect = .zero {
        didSet { needsDisplay = true }
    }

    var timelineFrame = OnboardingIntroTimeline.frame(at: 0) {
        didSet {
            updatePresentation()
            needsDisplay = true
        }
    }

    var reservePhrases: [String] = [] {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layoutFrame = frameRect
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        updatePresentation()
        setAccessibilityElement(true)
        setAccessibilityLabel("Relay Runner setup is getting started")
    }

    required init?(coder: NSCoder) {
        nil
    }

    private func updatePresentation() {
        alphaValue = timelineFrame.textOpacity
        guard timelineFrame.textBlurRadius > 0 else {
            layer?.filters = nil
            return
        }
        let blur: CIFilter
        if let existing = layer?.filters?.first(where: {
            ($0 as? CIFilter)?.name == "onboardingTextBlur"
        }) as? CIFilter {
            blur = existing
        } else {
            guard let created = CIFilter(name: "CIGaussianBlur") else { return }
            created.name = "onboardingTextBlur"
            layer?.filters = [created]
            blur = created
        }
        blur.setValue(timelineFrame.textBlurRadius, forKey: kCIInputRadiusKey)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let font = AppTypography.appKitFont(.onboardingHero)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = OnboardingIntroTextLayout.lineHeight
        paragraph.maximumLineHeight = OnboardingIntroTextLayout.lineHeight
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph,
        ]
        let visibleText = timelineFrame.renderedText as NSString
        let attributedText = NSMutableAttributedString(
            string: timelineFrame.renderedText,
            attributes: attributes
        )
        let cursorRange = visibleText.range(of: "/", options: .backwards)
        if cursorRange.location != NSNotFound {
            attributedText.addAttribute(
                .foregroundColor,
                value: NSColor.white.withAlphaComponent(timelineFrame.cursorOpacity),
                range: cursorRange
            )
        }
        let reserveCandidates = reservePhrases.isEmpty
            ? ["\(timelineFrame.activePhrase) /"]
            : reservePhrases
        let reserveWidth = reserveCandidates
            .map { ($0 as NSString).size(withAttributes: attributes).width }
            .max() ?? 0
        let drawRect = OnboardingIntroTextLayout.drawRect(
            in: layoutFrame,
            reserveWidth: reserveWidth,
            visibleWidth: visibleText.size(withAttributes: attributes).width
        )
        let textScale = OnboardingIntroTextLayout.swapScale(
            forOpacity: timelineFrame.textOpacity,
            reduceMotion: RelayLayerMotion.reduceMotion
        )
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext.current?.cgContext
        context?.translateBy(x: drawRect.midX, y: drawRect.midY)
        context?.scaleBy(x: textScale, y: textScale)
        context?.translateBy(x: -drawRect.midX, y: -drawRect.midY)
        // In a low window the rect is lower than a line, which would cut off
        // the descenders.
        var lineRect = drawRect
        lineRect.size.height = max(drawRect.height, OnboardingIntroTextLayout.lineHeight)
        attributedText.draw(in: lineRect)
        NSGraphicsContext.restoreGraphicsState()
    }
}
