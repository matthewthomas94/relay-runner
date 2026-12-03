import Foundation

enum OnboardingStepID: String, CaseIterable {
    case welcome
    case agentChoice
    case microphone
    /// Legacy resume value retained so older installs skip the removed step
    /// instead of failing to decode their saved onboarding state.
    case inputMonitoring
    case parentAccessibility
    case parentScreenRecording
    /// Legacy resume value from builds that showed one combined parent
    /// permission screen.
    case parentPermissions
    /// Installs the speech model, skills and the orchestrator. Stored as
    /// `pythonSetup` by releases that also set up a Python environment.
    case voiceSetup
    case agentLogin
    case ready
    case tutorialIntro
    case tutorialRecording
    case tutorialRecordingActive
    case tutorialPlayback
    case tutorialCancellation
    case tutorialWorkspace
    case tutorialSessionRetry

    /// Decodes a stored resume value, including the names older releases saved.
    init?(storedValue: String) {
        self.init(rawValue: storedValue == "pythonSetup" ? Self.voiceSetup.rawValue : storedValue)
    }
}

enum OnboardingResumeState {
    struct Snapshot: Equatable {
        let step: OnboardingStepID
        let provider: GeneralConfig.AgentProvider
        let parentPermissionsReviewed: Bool
    }

    private static let stepKey = "com.relayrunner.onboarding.resume.step"
    private static let providerKey = "com.relayrunner.onboarding.resume.provider"
    private static let parentReviewedKey = "com.relayrunner.onboarding.resume.parentPermissionsReviewed"
    private static let permissionsSkippedKey = "com.relayrunner.onboarding.resume.permissionsSkipped"

    /// RR-514: the person pressed Skip on a permission step, so this
    /// onboarding run goes straight past permissions, even after a relaunch.
    /// Skipped permissions can still be granted from Settings.
    static var permissionsSkipped: Bool {
        UserDefaults.standard.bool(forKey: permissionsSkippedKey)
    }

    static func markPermissionsSkipped() {
        UserDefaults.standard.set(true, forKey: permissionsSkippedKey)
    }

    private static let microphonePromptAfterRelaunchKey = "com.relayrunner.onboarding.resume.microphonePromptAfterRelaunch"

    /// Relay Runner relaunched to ask for a denied mic again, so the
    /// relaunched onboarding asks without another click.
    static func markMicrophonePromptAfterRelaunch() {
        UserDefaults.standard.set(true, forKey: microphonePromptAfterRelaunchKey)
    }

    static func consumeMicrophonePromptAfterRelaunch() -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: microphonePromptAfterRelaunchKey) else { return false }
        defaults.removeObject(forKey: microphonePromptAfterRelaunchKey)
        return true
    }

    static func save(step: OnboardingStepID,
                     provider: GeneralConfig.AgentProvider,
                     parentPermissionsReviewed: Bool) {
        let defaults = UserDefaults.standard
        defaults.set(step.rawValue, forKey: stepKey)
        defaults.set(provider.rawValue, forKey: providerKey)
        defaults.set(parentPermissionsReviewed, forKey: parentReviewedKey)
    }

    static func load() -> Snapshot? {
        let defaults = UserDefaults.standard
        guard let rawStep = defaults.string(forKey: stepKey),
              let step = OnboardingStepID(storedValue: rawStep) else {
            return nil
        }
        let rawProvider = defaults.string(forKey: providerKey)
        let provider = rawProvider
            .flatMap { GeneralConfig.AgentProvider(rawValue: $0) }
            ?? .codex
        return Snapshot(
            step: step,
            provider: provider,
            parentPermissionsReviewed: defaults.bool(forKey: parentReviewedKey)
        )
    }

    static func clear() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: stepKey)
        defaults.removeObject(forKey: providerKey)
        defaults.removeObject(forKey: parentReviewedKey)
        defaults.removeObject(forKey: permissionsSkippedKey)
        defaults.removeObject(forKey: microphonePromptAfterRelaunchKey)
    }
}
