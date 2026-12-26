import Foundation

enum OnboardingStepID: String, CaseIterable {
    case welcome
    case agentChoice
    case microphone
    case inputMonitoring
    case parentAccessibility
    case parentScreenRecording
    /// Legacy resume value from builds that showed one combined parent
    /// permission screen.
    case parentPermissions
    /// RR-661: use TrueWhisper or not, then camera access whatever the answer.
    case trueWhisper
    case camera
    /// RR-666: only after Use TrueWhisper with the camera allowed.
    case lipCalibration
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

    /// RR-620: each permission is its own step, saved so a relaunch (the
    /// microphone's, or macOS's after Input Monitoring or Screen Recording)
    /// returns to it.
    init?(permission: PermissionKind) {
        switch permission {
        case .microphone: self = .microphone
        case .inputMonitoring: self = .inputMonitoring
        case .accessibility: self = .parentAccessibility
        case .screenRecording: self = .parentScreenRecording
        case .camera: self = .camera
        }
    }

    var permission: PermissionKind? {
        switch self {
        case .microphone: return .microphone
        case .inputMonitoring: return .inputMonitoring
        case .parentAccessibility: return .accessibility
        case .parentScreenRecording: return .screenRecording
        case .camera: return .camera
        default: return nil
        }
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

    /// RR-661: the answer to onboarding's TrueWhisper step.
    enum TrueWhisperAnswer: String {
        case use
        case notNow
    }

    private static let trueWhisperAnswerKey = "com.relayrunner.onboarding.resume.trueWhisperAnswer"

    /// Kept until onboarding finishes. Nil until the step is answered.
    static var trueWhisperAnswer: TrueWhisperAnswer? {
        get { UserDefaults.standard.string(forKey: trueWhisperAnswerKey).flatMap(TrueWhisperAnswer.init) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: trueWhisperAnswerKey) }
    }

    private static let promptAfterRelaunchKey = "com.relayrunner.onboarding.resume.promptAfterRelaunch"

    /// Relay Runner relaunched to ask for a denied mic or camera again, so
    /// the relaunched onboarding asks without another click.
    static func markPromptAfterRelaunch(_ permission: PermissionKind) {
        UserDefaults.standard.set(permission.rawValue, forKey: promptAfterRelaunchKey)
    }

    static func consumePromptAfterRelaunch(_ permission: PermissionKind) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: promptAfterRelaunchKey) == permission.rawValue else { return false }
        defaults.removeObject(forKey: promptAfterRelaunchKey)
        return true
    }

    private static let requestedPermissionKey = "com.relayrunner.onboarding.resume.requestedPermission"

    /// The permission the person asked for on its step. macOS relaunches
    /// Relay Runner for some; a resumed run that finds it granted moves on.
    static func markPermissionRequested(_ permission: String) {
        UserDefaults.standard.set(permission, forKey: requestedPermissionKey)
    }

    static func consumeRequestedPermission() -> String? {
        let defaults = UserDefaults.standard
        let permission = defaults.string(forKey: requestedPermissionKey)
        defaults.removeObject(forKey: requestedPermissionKey)
        return permission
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
        defaults.removeObject(forKey: trueWhisperAnswerKey)
        defaults.removeObject(forKey: promptAfterRelaunchKey)
        defaults.removeObject(forKey: requestedPermissionKey)
    }
}
