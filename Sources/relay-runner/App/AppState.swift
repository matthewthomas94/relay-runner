import AppKit
import Foundation
import QuartzCore
import RelayRemoteProtocol
import SwiftUI
import UniformTypeIdentifiers

@Observable
final class AppState {
    enum ContinuityRecoveryComponentAction: Equatable {
        case restartSpeechCapture
        case restartTranscriptionDelivery
        case recoverBridge
        case restartDaemon
        case releaseForegroundProviderOwnership
        case launchForegroundProvider
    }

    enum ContinuityRecoveryDecision: Equatable {
        case apply(ContinuityRecoveryComponentAction)
        case reject(String)
    }

    struct ContinuityRecoveryBoundary: Equatable {
        let currentSessionID: String
        let currentRecoveryGeneration: String
        let currentCommandID: String?
        let provider: String
        let liveWorkActive: Bool
        let providerProcessRunning: Bool
        let stalledProviderTargetOwned: Bool
        let bridgeAlive: Bool
        let idempotencyAlreadyApplied: Bool
        let cooldownActive: Bool
    }

    struct ContinuityProviderReadyContext: Equatable {
        let nativeCommandID: String
        let commandID: String
        let provider: String
        let recoveryGeneration: String
        let previousProviderSessionID: String
        let providerSessionID: String?
        let appSessionID: String?
        let foregroundGateHandle: String?
        var discardUnacknowledgedClaim = false

        func authorizingReplacement(
            providerSessionID: String?,
            appSessionID: String?,
            foregroundGateHandle: String?,
            provider: String
        ) -> Self? {
            guard provider == self.provider,
                  let providerSessionID, !providerSessionID.isEmpty,
                  providerSessionID != previousProviderSessionID,
                  let appSessionID, !appSessionID.isEmpty,
                  let foregroundGateHandle, !foregroundGateHandle.isEmpty else {
                return nil
            }
            return Self(
                nativeCommandID: nativeCommandID,
                commandID: commandID,
                provider: self.provider,
                recoveryGeneration: recoveryGeneration,
                previousProviderSessionID: previousProviderSessionID,
                providerSessionID: providerSessionID,
                appSessionID: appSessionID,
                foregroundGateHandle: foregroundGateHandle,
                discardUnacknowledgedClaim: discardUnacknowledgedClaim
            )
        }

        func controlMessage(
            currentClaimIdentity: [String: Any]?,
            currentProvider: String,
            currentRecoveryGeneration: String?,
            currentProviderSessionID: String?
        ) -> String? {
            guard let currentClaimIdentity,
                  (currentClaimIdentity["relay_command_id"] as? String) == nativeCommandID,
                  ContinuityRecoveryRequest.opaqueIdentifier(
                    kind: "command",
                    nativeValue: nativeCommandID
                  ) == commandID,
                  currentProvider == provider,
                  currentRecoveryGeneration == recoveryGeneration,
                  let providerSessionID,
                  currentProviderSessionID == providerSessionID,
                  providerSessionID != previousProviderSessionID,
                  let appSessionID,
                  let foregroundGateHandle
            else { return nil }
            var payload: [String: Any] = [
                "type": "continuity_provider_ready",
                "event": "provider_ready",
                "provider": provider,
                "recovery_generation": recoveryGeneration,
                "previous_provider_session_id": previousProviderSessionID,
                "provider_session_id": providerSessionID,
                "app_session_id": appSessionID,
                "actor_role": "foreground_pm",
                "foreground_gate_handle": foregroundGateHandle,
                "discard_unacknowledged_claim": discardUnacknowledgedClaim,
            ]
            for field in [
                "relay_command_seq",
                "relay_command_id",
                "intent_id",
                "intent_delivery_id",
                "intent_claim_id",
                "intent_ack_id",
            ] {
                guard let value = currentClaimIdentity[field] else { return nil }
                payload[field] = value
            }
            guard let data = try? JSONSerialization.data(
                withJSONObject: payload,
                options: [.sortedKeys]
            ) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }

    enum SessionLaunchDestination: Equatable {
        case embedded
        case externalTerminal
    }

    enum MeetingNoteForegroundTransitionError: LocalizedError {
        case teardownTimedOut

        var errorDescription: String? {
            "The current work session did not release its foreground resources in time."
        }
    }

    struct SessionLaunchRequest: Equatable {
        let config: AppConfig
        let destination: SessionLaunchDestination
    }

    struct LaunchPlan: Equatable {
        let startsOverlay: Bool
        let startsAwareness: Bool
        let statusText: String?
    }

    struct NotchPresentation: Equatable {
        let status: NotchSessionStatus
        let activityLabels: [String]
        let workingProgressLabel: String?
    }

    struct BridgeRecoveryFailurePresentation: Equatable {
        let statusText: String
        let title: String
        let body: String
    }

    struct ProgramStatusPresentation: Equatable {
        let statusText: String
        let title: String
        let body: String
    }

    private struct BridgeWatchdogSample {
        let daemonAlive: Bool
        /// The recorded bridge process runs although the daemon probe missed.
        let bridgeProcessAlive: Bool
        /// RR-465: a probe could not run, so this sample proves nothing.
        let livenessUnknown: Bool
        let failedProbes: [String]
        let consumerAlive: Bool
        let hasSessionContext: Bool
        let pendingDeliveryState: ProcessManager.PendingVoiceCommandDeliveryState
        let stopRequested: Bool
        let managedProviderState: (process: AssistantManagedProviderProcess, state: AssistantManagedProviderProcess.State)?
    }

    var config: AppConfig
    var isRunning = false
    var statusText = "Idle"
    private(set) var isFirstRunExperienceActive = false

    private(set) var sttEngine: STTEngine?
    private(set) var meetingNoteSnapshot = MeetingNoteCoordinatorSnapshot(
        phase: .idle,
        noteID: nil,
        project: nil,
        liveHypothesisCount: 0,
        durableSegmentCount: 0,
        syncState: nil,
        errorMessage: nil
    ) {
        didSet { syncCommandCaptureOwnership() }
    }
    @ObservationIgnored private let checkForUpdatesAction: @MainActor () -> Void
    /// RR-609: Sparkle, for Relay App's update check and install.
    @ObservationIgnored private weak var updater: RelayUpdaterController?
    @ObservationIgnored private let refreshBundledOrchestratorDaemon: () async -> OrchestratorDaemonRefreshResult
    @ObservationIgnored private let refreshBundledServicesOnLaunch: Bool
    @ObservationIgnored let keepAwake = KeepAwakeController()
    @ObservationIgnored private let keepAwakeApprovalGuide = KeepAwakeApprovalGuide()
    @ObservationIgnored private let workspaceActivityStore = WorkspaceActivitySnapshotStore()
    @ObservationIgnored private var workspaceActivityTimer: Timer?
    @ObservationIgnored private var workspaceActivityTask: Task<Void, Never>?
    @ObservationIgnored private var workspaceActivityRefreshID = 0
    /// RR-471: load the board in the background once the activity poll has
    /// resolved its projects, at launch and again at each session start.
    @ObservationIgnored private var programBoardWarmUpPending = true
    @ObservationIgnored private var workspaceDiscoveryTask: Task<Void, Never>?
    @ObservationIgnored private var appTerminationObserver: NSObjectProtocol?
    @ObservationIgnored private var meetingNoteCoordinator: MeetingNoteCoordinator?
    @ObservationIgnored private var meetingNoteCoordinatorNotificationID: UUID?
    @ObservationIgnored private var meetingNoteStartTask: Task<MeetingNoteCoordinatorSnapshot, Error>?
    @ObservationIgnored private var meetingNoteRecoveryTask: Task<MeetingNoteCoordinatorSnapshot, Error>?
    @ObservationIgnored private var meetingNoteOptionGesture: NoteOptionGesture?
    @ObservationIgnored private var meetingNoteGestureGeneration = 0
    @ObservationIgnored private var meetingNoteTransitionID = 0
    /// Model changes apply at the next recording: a restart waits here while
    /// a command capture is still recording or finalizing.
    @ObservationIgnored private var pendingSTTRestartTask: Task<Void, Never>?
    /// One-time Parakeet v2 → Phonon 2 migration, gated by
    /// `STTModelPolicy.phononDefaultActive`.
    private(set) var phononMigration: STTPhononMigration?
    /// RR-663: the one place to read and change what voice input listens to.
    @ObservationIgnored lazy var voiceInput = VoiceInputSwitch(model: lipReadingModel, environment: .init(
        currentConfig: { [weak self] in self?.config.stt ?? SttConfig() },
        apply: { [weak self] stt in
            guard let self else { return }
            var next = self.config
            next.stt = stt
            self.saveConfig(next)
        },
        camera: { [weak self] in self?.permissions.camera ?? .notDetermined },
        requestCamera: { [weak self] answer in self?.permissions.requestCameraPrompt(completion: answer) }
    ))

    /// RR-659: the model that reads sentences from the lips: its download, its
    /// removal, and turning on the voice input that waits for it.
    @ObservationIgnored lazy var lipReadingModel: LipReadingModelInstall = LipReadingModelInstall(environment: .init(
        currentConfig: { [weak self] in self?.config.stt ?? SttConfig() },
        apply: { [weak self] stt in
            guard let self else { return }
            let changes = stt.voiceInput != self.config.stt.voiceInput
            var next = self.config
            next.stt = stt
            self.saveConfig(next)
            if changes { self.announceVoiceInput(stt.voiceInput) }
        },
        stopService: { [weak self] in
            self?.sttEngine?.stopLipReading()
            self?.lipCalibration.stopTraining()
        },
        canTurnOn: { [weak self] in
            guard let self else { return false }
            return !self.onboardingKeepsMicrophone && self.permissions.camera == .granted
        },
        downloadFailed: { [weak self] in
            // Onboarding lists the failure in its setup step.
            guard let self, !self.onboardingKeepsMicrophone else { return }
            self.showNoticeAfterStartup(.trueWhisperDownloadFailed)
        },
        installed: { [weak self] in self?.lipCalibration.resume() }
    ))

    /// RR-665: the user's own sentences and the personal lip reader trained on
    /// them. Unit tests have no service, so that they never touch the user's.
    @ObservationIgnored lazy var lipCalibration: LipCalibration = LipCalibration(environment: .init(
        binary: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            ? LipReadingProcess.binaryURL() : nil,
        isModelInstalled: { [weak self] in self?.lipReadingModel.isInstalled ?? false },
        stopService: { [weak self] in self?.sttEngine?.stopLipReading() },
        turnedOn: { [weak self] in
            self?.personalLipReaderNoticeWaits = true
            self?.showPersonalLipReaderNotice()
        }
    ))

    /// RR-661: onboarding's tutorial teaches speaking, so until onboarding is
    /// finished voice input is the microphone, whatever TrueWhisper is set to.
    private var onboardingKeepsMicrophone: Bool {
        isFirstRunExperienceActive || OnboardingController.sharedOnboardingInProgress()
    }

    /// The settings the engine runs with.
    static func engineConfig(_ stt: SttConfig, onboardingKeepsMicrophone: Bool) -> SttConfig {
        var stt = stt
        if onboardingKeepsMicrophone { stt.true_whisper = false }
        return stt
    }

    /// Goes on with the lip-reading model the user chose. During onboarding,
    /// onboarding starts the download in its own order.
    private func resumeLipReadingModel() {
        guard !onboardingKeepsMicrophone else { return }
        lipReadingModel.resumeIfChosen()
    }

    /// Voice input has changed by itself, because its model or the camera is
    /// there now. The notch says so once, when the engine has changed over.
    private func announceVoiceInput(_ input: VoiceInput) {
        guard input != .voice else { return }
        Task { @MainActor [weak self] in
            await self?.pendingSTTRestartTask?.value
            self?.showNoticeAfterStartup(input == .both ? .voiceAndTrueWhisperOn : .trueWhisperOn)
        }
    }

    /// RR-666: says once that lip calibration turned a personal reader on, when
    /// onboarding is finished and no other notice shows.
    private func showPersonalLipReaderNotice() {
        guard personalLipReaderNoticeWaits, !onboardingKeepsMicrophone, sessionSwitchNotice == nil else { return }
        personalLipReaderNoticeWaits = false
        showNoticeAfterStartup(.personalLipReaderOn)
    }

    var serviceLifecycleMessage: String?

    /// Populated when STTEngine.start() throws — surfaces a human-readable
    /// failure in the menu bar with a Retry Setup action. Nil when STT is
    /// healthy or still loading.
    private(set) var sttEngineError: String?
    private var sttSetupStartedAt: Date?
    private var sttSetupSucceeded = false

    /// Shared finite STT setup state for Settings and onboarding. Preparing
    /// status is allowed to be temporary only; success becomes Model ready
    /// (the mic is not claimed), while errors and timeouts become retryable failures.
    var setupRuntimeReadiness: SetupRuntimeReadiness {
        Self.setupRuntimeReadiness(
            engineStatusMessage: sttEngine?.statusMessage,
            engineError: sttEngineError,
            setupSucceeded: sttSetupSucceeded,
            startedAt: sttSetupStartedAt
        )
    }

    /// Translated version of `sttEngineError`, suitable for direct display.
    var sttEngineErrorTranslation: ErrorTranslator.Translation? {
        sttEngineError.map { ErrorTranslator.translate($0) }
    }

    let configManager = ConfigManager.shared
    let processManager = ProcessManager()
    /// RR-394: one embedded session per context; see `EmbeddedSessionRegistry`.
    let sessionRegistry = EmbeddedSessionRegistry()
    /// The focused context's session; a placeholder before any session starts.
    var embeddedTerminal: EmbeddedTerminalSession { sessionRegistry.focused }
    /// RR-556: the Workspace chat: each agent's panel mode, chat and
    /// terminal-needed state. See `AgentChatAppState.swift`.
    let agentChat = AgentChatModel()
    /// Bumped to move keyboard focus to the chat's text box.
    var agentChatFocusRequest = 0
    let permissions = PermissionsManager()
    private(set) var activeContext = AssistantSessionContext.general
    /// RR-445: the project the board shows after navigation moved it off the
    /// session's context. Navigation never selects, starts or focuses a session.
    @ObservationIgnored private var boardContext: AssistantSessionContext?
    private var shownContext: AssistantSessionContext { boardContext ?? activeContext }
    private(set) var conversationHistory: [AssistantConversationEntry] = []
    private(set) var conversationID = ""
    private(set) var contextSwitchMessage: String?
    var contextHistory: [AssistantConversationEntry] {
        conversationHistory.filter { $0.contextID == activeContext.id }
    }
    @ObservationIgnored private let assistantSessionStore = AssistantSessionStore()
    /// The native binding the provider hook writes for a session, which names
    /// its transcript; the Agents chat follows that file.
    func nativeBindingPath(transportSessionID: String) -> String {
        assistantSessionStore.bindingURL(transportSessionID: transportSessionID).path
    }
    @ObservationIgnored private var pendingContextSelection: AssistantSessionContext?
    @ObservationIgnored private var pendingContextSelectionShowsTerminal = true
    /// RR-646: the silent-microphone notice the notch was last given.
    @ObservationIgnored private var shownSilentInputNotice: SilentInputNotice?
    /// The brief notch outcome of a session wheel switch.
    @ObservationIgnored private var sessionSwitchNotice: SessionSwitchNotice?
    @ObservationIgnored private var sessionSwitchNoticeExpiry: DispatchWorkItem?
    /// RR-508: a leftover notice that arrived while "Starting up..." held the notch.
    @ObservationIgnored private var pendingStartupNotice: SessionSwitchNotice?
    @ObservationIgnored private var personalLipReaderNoticeWaits = false
    @ObservationIgnored private var continuationSourceReady = false
    @ObservationIgnored private var locallyCancelledContinuationID: String?
    /// Launch owner identity per context; a continuation is delivered to its
    /// destination context's own session, focused or not.
    @ObservationIgnored private var continuationDestinationOwners: [String: [String: String]] = [:]
    /// Contexts whose provider launched by resuming a saved conversation and isn't ready yet.
    @ObservationIgnored private(set) var resumingContextIDs: Set<String> = []
    var canClearContextContinuation: Bool { assistantSessionStore.pendingContinuation != nil }
    /// RR-394: the context whose spool the shared voice bridge publishes into.
    /// RR-398: it follows the focused live context via `__FOCUS__`. Voice
    /// delivery and continuity recovery act on it.
    @ObservationIgnored private var voiceContextID: String?
    /// The `__FOCUS__` datagrams the running bridge last accepted.
    @ObservationIgnored private var sentVoiceFocus: [String] = []
    private var voiceContext: AssistantSessionContext {
        voiceContextID.flatMap { assistantSessionStore.document.bindings[$0]?.context } ?? activeContext
    }
    private var voiceSession: EmbeddedTerminalSession {
        voiceContextID.flatMap { sessionRegistry.sessions[$0] } ?? embeddedTerminal
    }
    @ObservationIgnored private var lastContextReconciliation = Date.distantPast

    // @ObservationIgnored: @Observable's macro expansion doesn't compose with
    // `lazy`. The controller is stateless from the UI's perspective — views
    // observe PermissionsManager directly — so hiding it from observation
    // costs nothing.
    @ObservationIgnored lazy var onboarding: OnboardingController = {
        OnboardingController(
            permissions: permissions,
            getWorkingDirectory: { [weak self] in self?.config.general.working_directory ?? "" },
            getAgentProvider: { [weak self] in self?.config.general.provider ?? .codex },
            setAgentProvider: { [weak self] provider in
                guard let self else { return }
                var newConfig = self.config
                newConfig.general.selectProvider(provider)
                self.saveConfig(newConfig)
            },
            setWorkingDirectory: { [weak self] path in
                guard let self else { return }
                var newConfig = self.config
                newConfig.general.working_directory = path
                self.saveConfig(newConfig, forceWorkspaceDiscovery: true)
            },
            usesProjectRegistryV2: ProjectRegistryV2Rollout.isEnabled(),
            setOnboardingNotchOverrideActive: { [weak self] active in
                self?.setOnboardingNotchOverrideActive(active)
            },
            setFirstRunExperienceActive: { [weak self] active in
                self?.setFirstRunExperienceActive(active)
            },
            requestPermissionSetup: { [weak self] kind, source, purpose in
                self?.requestPermissionSetup(kind, source: source, purpose: purpose)
            },
            cancelPermissionSetup: { [weak self] source in
                self?.cancelPermissionSetup(source: source)
            },
            shouldDeferPermissionAdvance: { [weak self] kind in
                self?.permissionSetupCoordinator.shouldDeferAutoAdvance(for: kind) ?? false
            },
            trueWhisper: OnboardingTrueWhisper(
                isOn: { [weak self] in
                    guard let self else { return false }
                    return self.voiceInput.selected(in: self.config.stt) != .voice
                },
                use: { [weak self] in self?.lipReadingModel.choose(.both) },
                leaveOff: { [weak self] in self?.lipReadingModel.turnOff() },
                calibration: lipCalibration
            ),
            // RR-565: the last probe, so resuming never blocks the main thread.
            runtimeAlreadyInstalled: { [weak self] _ in
                self?.setupReadiness.snapshot.unfinished(at: .voiceSetup).isEmpty ?? false
            },
            refreshSetupReadiness: { [weak self] completion in
                self?.refreshSetupReadiness(completion: completion)
            },
            setupReadiness: { [weak self] in
                self?.setupReadiness.snapshot ?? .ready
            },
            refreshAgentReadiness: { [weak self] provider, completion in
                let workingDirectory = WorkspaceFolder.url(
                    from: self?.config.general.working_directory ?? ""
                ).path
                AgentAuth.refreshReadiness(
                    for: provider,
                    workingDirectory: workingDirectory,
                    completion: completion
                )
            },
            onOpenExternalWindow: { [weak self] in
                self?.suspendWorkspaceForExternalWindow()
            },
            prepareTutorialSpeech: { [weak self] in
                self?.prepareOnboardingTutorialSpeech() ?? false
            },
            stopTutorialSpeech: { [weak self] in
                self?.stopOnboardingTutorialSpeech()
            },
            openWorkspaceAfterCompletion: { [weak self] in
                self?.showWorkspaceWork()
            },
            tutorialSpeechReadiness: { [weak self] in
                self?.setupRuntimeReadiness ?? .notStarted
            },
            tutorialRecordingProbe: { [weak self] in
                self?.onboardingTutorialRecordingProbe() ?? OnboardingTutorialRecordingProbe()
            },
            tutorialHoldsToTalk: { [weak self] in
                self?.config.stt.holdsToTalk ?? false
            },
            tutorialKeyMonitorAttached: { [weak self] in
                self?.sttEngine?.isGlobalKeyMonitorAttached ?? false
            },
            toggleTutorialRecording: { [weak self] in
                _ = self?.sttEngine?.toggleRecording()
            },
            retryTutorialSpeechSetup: { [weak self] in
                self?.retrySTTSetup()
            }
        )
    }()
    /// RR-565: the one setup readiness model every surface reads.
    let setupReadiness = SetupReadinessModel()
    @ObservationIgnored private let permissionNotifier = PermissionNotifier()
    @ObservationIgnored private let permissionRelaunchGuard = PermissionRelaunchGuard()
    @ObservationIgnored private lazy var permissionSetupCoordinator = PermissionSetupCoordinator(
        permissions: permissions,
        setSetupNotchState: { [weak self] state in
            self?.setPermissionSetupNotchState(state)
        },
        prepareForExternalWindow: { [weak self] permission in
            self?.prepareForPermissionExternalWindow(permission)
        }
    )

    /// One-shot wizard that fires when MCP detects a not-yet-onboarded
    /// parent terminal/IDE. AppState owns the controller; the bus calls into
    /// it via the closures wired in `startOverlay`. @ObservationIgnored
    /// because the controller's window lifecycle is imperative — UI doesn't
    /// observe it directly.
    @ObservationIgnored private let parentOnboardingController = ParentOnboardingController()

    // Phase 2: Awareness overlay
    let stateMachine = StateMachine()
    private var overlayController: OverlayController?
    @ObservationIgnored private let programBoardOverlay = ProgramBoardOverlayController()
    @ObservationIgnored private let sessionWheel = SessionWheelController()
    @ObservationIgnored private let notchStatusController = NotchStatusController()
    /// RR-617: the card under the notch for snippets and reply links, made on first use.
    @ObservationIgnored private var notchCardStorage: AnyObject?
    private var perimeterOverlay: PerimeterOverlayManager?
    private var eventBus: StateEventBus?
    /// `Remote: <device>` while a Relay Remote phone is connected.
    private(set) var remoteStatusLabel: String?
    /// RR-459: a Settings page Relay App asked for; the Settings view selects it and clears this.
    var requestedSettingsCategory: SettingsCategory?
    @ObservationIgnored private lazy var remoteDeviceSession: RelayRemoteDeviceSession = {
        let session = RelayRemoteDeviceSession(
            gate: AppStateRemoteGate(owner: self),
            keepAwake: IOKitKeepAwake()
        )
        session.onChange = { [weak self] in
            guard let self else { return }
            let wasRemote = self.remoteStatusLabel != nil
            self.remoteStatusLabel = self.remoteDeviceSession.statusLabel
            if !wasRemote, self.remoteStatusLabel != nil { self.keepAwakeForRemoteMode() }
            self.syncNotchActivitySurface()
        }
        return session
    }()
    private var actionsBus: ActionsConfirmBus?
    /// RR-456: lets a paired phone list projects and start or stop a session.
    @ObservationIgnored private var sessionControlServer: RelaySessionControlServer?
    @ObservationIgnored private var orbStatePushScheduled = false
    /// RR-534: the session control the phone's commands reach, for agents the bridge asks to start.
    @ObservationIgnored private var remoteSessionControl: RelaySessionControl?
    /// RR-563: a started session's greeting held until the phone reattaches.
    /// RR-565: greetings held until their provider passes its launch gate.
    @ObservationIgnored private var startupGreetings = StartupGreetingGate()
    /// RR-534: the agent started for a phone message and the context focused before it.
    @ObservationIgnored private var remoteStartFocusRestore: (agent: SessionAgent, contextID: String)?
    private var sttPollTimer: Timer?
    /// RR-622: one pass of the STT poll; nil while the overlay is stopped.
    @ObservationIgnored private var sttPollPass: (() -> Void)?
    private var notchActivityPollingActive = false
    private var notchActivityRunStates: [RunState] = []
    private var notchActivityTickets: [Ticket] = []
    /// Whether a ready ticket waits on a predecessor, worked out once per
    /// activity refresh instead of on every 20 Hz STT poll (RR-449).
    @ObservationIgnored private var notchActivityHasWaitingDependency = false
    private var notchActivityTicketsByRunKey: [String: Ticket] = [:]
    private var workspaceActivitySnapshot = WorkspaceActivitySnapshot.empty
    private var onboardingNotchOverrideActive = false
    private var permissionSetupNotchState: PermissionSetupNotchState?
    private var bridgeWatchdog: Timer?
    private var bridgeWatchdogTask: Task<Void, Never>?
    private var programStatusTask: Task<Void, Never>?
    /// True while a menu-started terminal session owns the bridge.
    private var menuSessionActive = false {
        didSet {
            syncNotchStatusSurface()
            syncCommandCaptureOwnership()
            updateSTTPollTimer()
        }
    }
    @ObservationIgnored private var activeSessionLaunchConfig: AppConfig?
    @ObservationIgnored private var continuityRecoveryGenerationBySession: [String: String] = [:]
    @ObservationIgnored private var appliedContinuityRecoveryKeys: Set<String> = []
    @ObservationIgnored private var releasedContinuityProviderTargets: Set<String> = []
    @ObservationIgnored private var continuityRecoveryCooldowns: [String: CFTimeInterval] = [:]
    @ObservationIgnored private var pendingContinuityProviderReady: ContinuityProviderReadyContext?
    @ObservationIgnored private var userDeliveryRecoveryPending = false
    @ObservationIgnored private let projectRegistryV2 = ProjectRegistryV2Service.makeIfEnabled()
    @ObservationIgnored private let projectScopeCoordinator = ProjectScopeCoordinator()
    @ObservationIgnored private var activeSessionProjectScopeToken: ConfirmedProjectScopeToken?
    /// Cached by the watchdog so the 20fps poll timer avoids spawning pgrep.
    private var bridgeAliveCache = false {
        didSet {
            // A restarted bridge forgets every target but its startup session.
            if bridgeAliveCache { syncVoiceFocus() } else { sentVoiceFocus = [] }
            syncNoteRecording(bridgeRestarted: bridgeAliveCache && !oldValue)
            syncNotchStatusSurface()
            syncCommandCaptureOwnership()
            updateSTTPollTimer()
        }
    }
    /// RR-673: the note recording the bridge, and the phones, last heard of.
    @ObservationIgnored private var noteRecordingSent = false
    @ObservationIgnored private var noteRecordingShown = false
    private var bridgeManagedProviderState: (process: AssistantManagedProviderProcess, state: AssistantManagedProviderProcess.State)? {
        didSet {
            guard oldValue?.process != bridgeManagedProviderState?.process
                    || oldValue?.state != bridgeManagedProviderState?.state else { return }
            syncNotchStatusSurface()
            syncCommandCaptureOwnership()
            updateSTTPollTimer()
        }
    }
    private var wasRecording = false
    /// RR-640: types finished dictations at the cursor.
    @ObservationIgnored private let dictationInserter = DictationInserter.live
    private var onboardingTutorialSpeechActive = false
    private var observedRecordingStartedSerial = 0
    private var observedSpeechDetectedSerial = 0
    private var observedDeliveredTranscriptSerial = 0
    /// When you last sent speech, for `followSpeakingAgent`.
    private var followObservedTranscriptSerial = 0
    private var lastTranscriptDeliveredAt: Date?
    private var observedTutorialTranscriptSerial = 0
    private var observedCaptureOwnerRequestedSerial = 0
    /// Caps Lock state when the session prompt was shown — any toggle dismisses it.
    private var sessionPromptCapsState = false
    private var sessionPromptGate = SessionPromptGate()
    /// Grace period: don't let the watchdog revert a session before the bridge has time to start.
    private var sessionStartTime: Date = .distantPast
    private var pendingSessionLaunchID: UUID?
    /// A session was asked for and its process is not up yet.
    var isLaunchingSession: Bool { pendingSessionLaunchID != nil }
    /// Has the bridge for the current menu-started session been observed alive at least once?
    /// Used to distinguish "still starting up" from "came up and then died".
    private var sessionBridgeSeen = false {
        didSet {
            guard oldValue != sessionBridgeSeen else { return }
            syncNotchStatusSurface()
        }
    }
    /// Session-level contract shared by the bridge and app overlay. Tutorial
    /// sessions suppress the bridge greeting, including after recovery.
    private var activeSessionSuppressesStartupGreeting = false
    private var bridgeRecoveryInFlight = false {
        didSet {
            syncNotchStatusSurface()
            syncCommandCaptureOwnership()
        }
    }
    private var programBoardLoadingState: ProgramBoardLoadingState = .idle
    private var lastBridgeRecoveryAt: Date = .distantPast
    private static let bridgeRecoveryCooldown: TimeInterval = 15
    /// RR-447/RR-465: consecutive dead samples and when the bridge was
    /// first found unreachable.
    @ObservationIgnored private var bridgeLivenessHistory = BridgeLivenessHistory()
    /// RR-465: the probes that failed in the latest sample, for diagnostics.
    @ObservationIgnored private var bridgeLivenessFailedProbes: [String] = []
    /// A live bridge process may stay unreachable this long (provider resume,
    /// busy daemon or app) before the watchdog relaunches it.
    static let liveBridgeUnreachableGrace: TimeInterval = 60
    /// The uncertain message last surfaced in the notch, so it is shown once.
    @ObservationIgnored private var surfacedInboxRecoveryBlocker: InboxRecoveryBlocker?
    private var bridgeRecoverySuppressedForUpdate = false
    @ObservationIgnored private var updateRelaunchObserver: NSObjectProtocol?
    /// Per-bridge-session flag for the per-parent permissions wizard. False at
    /// startup and after any bridge death; flipped true once the watchdog has
    /// either surfaced the wizard for this session or confirmed the parent is
    /// already onboarded. Without this, the watchdog's per-tick retry (needed
    /// to handle MCP's `parent_detected` arriving after the bridge transition)
    /// would re-open the wizard window every 3s while it's dismissed.
    private var wizardShownForCurrentBridgeSession = false

    /// Whether any voice session is active (for menu bar UI). Covers both
    /// menu-started Start Session terminals and externally-started bridges
    /// (the /relay-bridge slash command). The watchdog flips bridgeAliveCache
    /// within ~3 seconds of an external bridge coming up, so /relay-bridge
    /// users see the menu reflect their session promptly.
    var hasActiveSession: Bool {
        // The 20 Hz STT poll reads this. Answer from the in-memory flags
        // before the remaining inputs read session files from disk (RR-440).
        if menuSessionActive || bridgeRecoveryInFlight { return true }
        let binding = assistantSessionStore.binding(for: voiceContext)
        return Self.voiceSessionIsActive(
            menuSessionActive: menuSessionActive,
            bridgeAlive: bridgeAliveCache,
            bridgeMatchesContext: bridgeMatchesActiveContext,
            bridgeRecoveryInFlight: bridgeRecoveryInFlight,
            embeddedPhase: voiceSession.phase,
            managedBinding: binding,
            managedProviderState: bridgeManagedProviderState.flatMap { $0.process == binding?.managedProcess ? $0.state : nil },
            bridgeProviderSessionID: ProcessManager.currentProviderSessionID()
        )
    }

    static func voiceSessionIsActive(
        menuSessionActive: Bool,
        bridgeAlive: Bool,
        bridgeMatchesContext: Bool,
        bridgeRecoveryInFlight: Bool,
        embeddedPhase: EmbeddedTerminalSession.Phase,
        managedBinding: AssistantSessionStore.Binding?,
        managedProviderState: AssistantManagedProviderProcess.State?,
        bridgeProviderSessionID: String?
    ) -> Bool {
        if menuSessionActive || bridgeRecoveryInFlight { return true }
        guard bridgeAlive, bridgeMatchesContext else { return false }
        // A surviving app-owned bridge cannot reconnect its interrupted
        // provider by itself. Keep Start available for explicit recovery;
        // unrelated standalone bridges retain their existing session behavior.
        if !embeddedPhase.isActive, managedBinding?.lifecycle == .interrupted,
           let transport = managedBinding?.transportSessionID, !transport.isEmpty,
           transport == bridgeProviderSessionID {
            // An app-launched external Terminal provider may survive a restart.
            // A live or unverifiable owner remains active until proven absent.
            return managedProviderState != .exited && managedProviderState != .stale
        }
        return true
    }

    private var bridgeMatchesActiveContext: Bool {
        guard let bridge = processManager.bridgeRecoveryContext() else { return false }
        return AssistantSessionStore.samePath(bridge.workingDirectory, voiceContext.workingDirectory)
    }

    /// Session-level microphone owner policy. Command capture may run only for
    /// an active Claude or Codex voice session (embedded, external bridge, or a
    /// bridge retained through provider reconnect) or the projectless onboarding
    /// voice tutorial. Note Taker owns its own capture, so command capture yields.
    /// A session that is still starting up has nothing ready to accept a command.
    static func commandCaptureAllowed(
        hasActiveSession: Bool,
        sessionControlsTutorialActive: Bool,
        noteOwnsForeground: Bool,
        sessionStartingUp: Bool = false
    ) -> Bool {
        !noteOwnsForeground && (sessionControlsTutorialActive || (hasActiveSession && !sessionStartingUp))
    }

    /// Whether a Settings reference recording may open the microphone now.
    var referenceRecordingAllowed: Bool {
        hasActiveSession && !meetingNoteSnapshot.phase.ownsForeground
    }

    private func syncCommandCaptureOwnership() {
        guard let engine = sttEngine else { return }
        engine.setCaptureAllowed(Self.commandCaptureAllowed(
            hasActiveSession: hasActiveSession,
            sessionControlsTutorialActive: onboardingTutorialSpeechActive,
            noteOwnsForeground: meetingNoteSnapshot.phase.ownsForeground,
            // Never drop a recording already in flight for another session.
            sessionStartingUp: bridgeStartingUp && !engine.isRecording
        ))
    }

    private var bridgeStartingUp: Bool {
        menuSessionActive && !sessionBridgeSeen && !bridgeRecoveryInFlight
    }

    private func syncNotchStatusSurface() {
        notchStatusController.setActive(overlayController != nil)
        syncNotchActivitySurface()
    }

    private func setOnboardingNotchOverrideActive(_ active: Bool) {
        guard onboardingNotchOverrideActive != active else { return }
        onboardingNotchOverrideActive = active
        syncNotchStatusSurface()
        updateSTTPollTimer()
        // Setup closing, finished or not: Finish setup follows a fresh probe.
        if !active { refreshSetupReadiness() }
    }

    private func setFirstRunExperienceActive(_ active: Bool) {
        guard isFirstRunExperienceActive != active else { return }
        isFirstRunExperienceActive = active
        updateSTTPollTimer()
        if active {
            programBoardOverlay.hide()
        } else {
            resumeLipReadingModel()
        }
        // TrueWhisper gives way to the microphone for onboarding, and comes
        // back after it.
        if isRunning, config.stt.true_whisper, sttEngine?.readsLips == onboardingKeepsMicrophone {
            restartSTTAfterCurrentRecording()
        }
        if !active {
            // After the notice that voice input has changed.
            Task { @MainActor [weak self] in
                await self?.pendingSTTRestartTask?.value
                self?.showPersonalLipReaderNotice()
            }
        }
    }

    static func allowsAppShellAccess(
        firstRunExperienceActive: Bool,
        sharedOnboardingInProgress: Bool = false
    ) -> Bool {
        !firstRunExperienceActive && !sharedOnboardingInProgress
    }

    static func routeWorkspaceToggleRequest(
        consumeForTutorial: Bool,
        toggleWorkspace: () -> Void,
        completeTutorial: () -> Void
    ) {
        if consumeForTutorial {
            completeTutorial()
        } else {
            toggleWorkspace()
        }
    }

    private var allowsAppShellAccess: Bool {
        Self.allowsAppShellAccess(
            firstRunExperienceActive: isFirstRunExperienceActive,
            sharedOnboardingInProgress: OnboardingController.sharedOnboardingInProgress()
        )
    }

    func requestPermissionSetup(_ kind: PermissionKind,
                                source: PermissionSetupSource,
                                purpose: String = "") {
        permissionSetupCoordinator.request(kind, source: source, purpose: purpose)
    }

    enum DeniedPermissionChoice: Equatable {
        case relaunch
        case openSettings
        case cancel
    }

    /// A denied mic or camera can only be asked for again by a relaunched
    /// Relay Runner (see `PermissionsManager.onAskAgainAfterDenial`).
    /// Onboarding relaunches straight away and asks again when it is back;
    /// anywhere else the person chooses first, since a relaunch stops any
    /// running agents.
    private func askAgainAfterDenial(_ kind: PermissionKind) {
        let duringOnboarding = isFirstRunExperienceActive
        if !duringOnboarding {
            switch confirmRelaunchToAskAgain(kind) {
            case .relaunch:
                break
            case .openSettings:
                permissions.openSettings(for: kind)
                return
            case .cancel:
                return
            }
        }
        guard permissions.resetEntryForPromptAfterRelaunch(kind) else {
            permissions.openSettings(for: kind)
            return
        }
        if duringOnboarding {
            OnboardingResumeState.markPromptAfterRelaunch(kind)
        } else {
            PermissionsManager.markPromptAfterRelaunch(kind)
        }
        // Without the watcher the next launch still asks.
        guard permissionRelaunchGuard.arm(reason: "the \(kind.displayName) prompt") else { return }
        NSApp.terminate(nil)
    }

    private func confirmRelaunchToAskAgain(_ kind: PermissionKind) -> DeniedPermissionChoice {
        let alert = NSAlert()
        alert.messageText = Self.deniedPermissionTitle(kind)
        alert.informativeText = Self.deniedPermissionDetail(kind, agentsRunning: !runningAgents.isEmpty)
        alert.addButton(withTitle: "Relaunch")
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .relaunch
        case .alertSecondButtonReturn: return .openSettings
        default: return .cancel
        }
    }

    static func deniedPermissionTitle(_ kind: PermissionKind) -> String {
        "Relaunch Relay Runner to allow the \(kind.displayName.lowercased())?"
    }

    static func deniedPermissionDetail(_ kind: PermissionKind, agentsRunning: Bool) -> String {
        let base = "\(kind.displayName) access was turned off for Relay Runner. macOS asks again only after "
            + "Relay Runner relaunches, or you can turn it on in System Settings."
        return agentsRunning ? base + " Relaunching stops the running agents." : base
    }

    /// Asks for a mic or camera that a relaunch reset. Onboarding asks for
    /// its own mic and camera steps.
    private func askForPermissionAfterRelaunch() {
        switch PermissionsManager.consumePromptAfterRelaunch() {
        case .microphone:
            permissions.requestMicrophonePrompt { _ in }
        case .camera:
            permissions.requestCameraPrompt { _ in }
        case .accessibility, .inputMonitoring, .screenRecording, nil:
            break
        }
    }

    private func prepareForPermissionExternalWindow(_ kind: PermissionKind) {
        guard kind.opensSystemSettingsDuringSetup else { return }
        suspendWorkspaceForExternalWindow()
        permissionRelaunchGuard.armIfNeeded(for: kind)
    }

    /// Keep Awake's one-time approval opens Login Items, so the wheel and Workspace step
    /// aside like they do for a privacy permission, and a tile beside Settings shows the switch.
    private func keepAwakeStateChanged(from previous: KeepAwakeState, to next: KeepAwakeState) {
        if next == .awaitingApproval {
            sessionWheel.dismiss()
            suspendWorkspaceForExternalWindow()
            keepAwakeApprovalGuide.show()
        } else if previous == .awaitingApproval {
            if next == .enabling || next.isOn {
                keepAwakeApprovalGuide.showAllowed()
            } else {
                keepAwakeApprovalGuide.dismiss()
            }
        }
    }

    func cancelPermissionSetup(source: PermissionSetupSource? = nil) {
        permissionSetupCoordinator.cancel(source: source)
    }

    private func setPermissionSetupNotchState(_ state: PermissionSetupNotchState?) {
        guard permissionSetupNotchState != state else { return }
        permissionSetupNotchState = state
        syncNotchStatusSurface()
    }

    private func startNotchActivityPolling() {
        notchActivityPollingActive = true
        updateWorkspaceActivityPolling()
        refreshWorkspaceActivity()
    }

    private func stopNotchActivityPolling() {
        notchActivityPollingActive = false
        updateWorkspaceActivityPolling()
        notchActivityRunStates = []
        notchActivityTickets = []
        notchActivityHasWaitingDependency = false
        notchActivityTicketsByRunKey = [:]
        notchStatusController.clearWorkingActivity()
    }

    private func refreshWorkspaceActivity(
        invalidateRoute: Bool = false,
        completion: (() -> Void)? = nil
    ) {
        if invalidateRoute {
            workspaceActivityRefreshID += 1
            workspaceActivityTask?.cancel()
            workspaceActivityTask = nil
            workspaceActivitySnapshot = .empty
        }
        guard workspaceActivityTask == nil else { return }
        let bridgeSessionAlive = hasActiveSession
        workspaceActivityRefreshID += 1
        let refreshID = workspaceActivityRefreshID
        workspaceActivityTask = Task { @MainActor [weak self, workspaceActivityStore] in
            if invalidateRoute {
                await workspaceActivityStore.cancel(invalidate: true)
            }
            let snapshot = await workspaceActivityStore.refresh(
                bridgeSessionAlive: bridgeSessionAlive
            )
            guard let self, self.workspaceActivityRefreshID == refreshID else { return }
            self.workspaceActivityTask = nil
            guard !Task.isCancelled else { return }
            self.workspaceActivitySnapshot = snapshot
            self.programBoardOverlay.boardFilesDidChange(snapshot.ticketFileRevisions)
            if self.programBoardWarmUpPending, self.programBoardOverlay.warmUp() {
                self.programBoardWarmUpPending = false
            }
            if self.hasActiveSession {
                self.notchActivityRunStates = snapshot.runStates
                self.notchActivityTickets = snapshot.tickets
                self.notchActivityHasWaitingDependency =
                    NotchActivityLabelPlanner.hasWaitingDependency(in: snapshot.tickets)
                self.notchActivityTicketsByRunKey = snapshot.ticketsByRunKey
            } else {
                self.clearNotchActivityProjectState(cancelRefresh: false)
            }
            self.syncNotchActivitySurface()
            if invalidateRoute {
                self.programBoardOverlay.refreshProjectScopeAfterRegistryChange()
            } else {
                self.programBoardOverlay.refreshRouteIfNeeded()
            }
            completion?()
        }
    }

    private func cancelWorkspaceActivityRefresh(invalidate: Bool) {
        workspaceActivityRefreshID += 1
        workspaceActivityTask?.cancel()
        workspaceActivityTask = nil
        Task { [workspaceActivityStore] in
            await workspaceActivityStore.cancel(invalidate: invalidate)
        }
        if invalidate {
            workspaceActivitySnapshot = .empty
        }
    }

    private func clearNotchActivityProjectState(cancelRefresh: Bool = true) {
        if cancelRefresh {
            cancelWorkspaceActivityRefresh(invalidate: false)
        }
        notchActivityRunStates = []
        notchActivityTickets = []
        notchActivityHasWaitingDependency = false
        notchActivityTicketsByRunKey = [:]
        syncNotchActivitySurface()
    }

    private func syncNotchActivitySurface() {
        if let presentation = Self.setupNotchPresentation(
            onboardingActive: onboardingNotchOverrideActive,
            permissionState: permissionSetupNotchState
        ) {
            notchStatusController.setPresentation(
                status: presentation.status,
                activityLabels: presentation.activityLabels,
                workingProgressLabel: presentation.workingProgressLabel
            )
            return
        }

        if let note = meetingNoteSnapshot.notchPresentation {
            notchStatusController.setPresentation(
                status: note.status,
                activityLabels: note.label.map { [$0] } ?? [],
                workingProgressLabel: note.label,
                pinsWorkingLabel: note.pinsLabel
            )
            return
        }

        // RR-565: until setup is finished the resting notch says so, and a
        // click on it reopens setup.
        if !hasActiveSession, let label = finishSetupLabel {
            notchStatusController.setPresentation(
                status: .notWorking,
                activityLabels: [label],
                workingProgressLabel: nil
            )
            return
        }

        let boardIsLoading = programBoardLoadingState != .idle
        let boardContentLoading = programBoardLoadingState == .loadingContent
        guard hasActiveSession || boardIsLoading || stateMachine.storyboardDemoEnabled
            || sessionSwitchNotice != nil else {
            notchStatusController.setPresentation(
                status: .notWorking,
                activityLabels: [],
                workingProgressLabel: nil
            )
            return
        }

        let foregroundActivityLabel =
            NotchActivityLabelPlanner.label(forWorkingProgress: stateMachine.currentWorkingProgress())
        let voiceTargetName = listeningVoiceTargetName
        let playbackTargetName = playingVoiceTargetName
        let switchNotice = sessionSwitchNotice
        let remoteDeviceLabel = remoteStatusLabel
        let labels = NotchActivityLabelPlanner.labels(
            for: stateMachine.state,
            foregroundActivity: foregroundActivityLabel,
            activeRuns: notchActivityRunStates,
            tickets: notchActivityTickets,
            bridgeRecoveryInFlight: bridgeRecoveryInFlight,
            bridgeStartingUp: bridgeStartingUp,
            boardContentLoading: boardContentLoading,
            voiceTargetName: voiceTargetName,
            playbackTargetName: playbackTargetName,
            switchNotice: switchNotice,
            remoteDeviceLabel: remoteDeviceLabel
        )
        let hoverActivityLabel = NotchActivityLabelPlanner.hoverLabel(
            for: stateMachine.state,
            foregroundActivity: foregroundActivityLabel,
            activeRuns: notchActivityRunStates,
            tickets: notchActivityTickets,
            bridgeRecoveryInFlight: bridgeRecoveryInFlight,
            bridgeStartingUp: bridgeStartingUp,
            boardContentLoading: boardContentLoading,
            voiceTargetName: voiceTargetName,
            playbackTargetName: playbackTargetName,
            switchNotice: switchNotice,
            remoteDeviceLabel: remoteDeviceLabel,
            ticketForRun: { [notchActivityTicketsByRunKey] run in
                let repoPath = URL(fileURLWithPath: run.repoPath).resolvingSymlinksInPath().path
                return notchActivityTicketsByRunKey[
                    Self.notchActivityRunKey(repoPath: repoPath, ticketId: run.ticketId)
                ]
            }
        )
        // A waiting dependency is precomputed per activity refresh; with no
        // tickets the planner checks everything else.
        let hasActiveWork = notchActivityHasWaitingDependency || NotchActivityLabelPlanner.hasActiveWork(
            state: stateMachine.state,
            foregroundActivity: foregroundActivityLabel,
            activeRuns: notchActivityRunStates,
            tickets: [],
            bridgeRecoveryInFlight: bridgeRecoveryInFlight,
            bridgeStartingUp: bridgeStartingUp,
            boardIsLoading: boardIsLoading
        )
        notchStatusController.setPresentation(
            status: NotchSessionStatus.resolve(
                for: stateMachine.state,
                hasActivityLabels: hasActiveWork || switchNotice != nil || remoteDeviceLabel != nil,
                boardIsLoading: boardIsLoading
            ),
            activityLabels: labels,
            workingProgressLabel: hoverActivityLabel,
            pinsWorkingLabel: NotchVisualLabelAllowlist.presentation(
                for: stateMachine.state,
                bridgeStartingUp: bridgeStartingUp,
                boardContentLoading: boardContentLoading,
                switchNotice: switchNotice
            ).pinsLabel
        )
    }

    static let finishSetupSessionMessage = "Finish setup to start a session."

    /// RR-565: probes every required setup item off the main thread; the menu
    /// bar and notch follow the result.
    func refreshSetupReadiness(completion: ((SetupReadinessSnapshot) -> Void)? = nil) {
        setupReadiness.refresh { [weak self] snapshot in
            self?.syncNotchActivitySurface()
            completion?(snapshot)
        }
    }

    /// RR-565: the menu bar's and notch's Finish setup. Probes again, then
    /// reopens setup at the first unfinished item.
    func finishSetup() {
        refreshSetupReadiness { [weak self] snapshot in
            guard let self else { return }
            guard let item = snapshot.firstUnfinished else {
                // Ready after all: nothing to finish unless onboarding itself was left open.
                if OnboardingController.sharedOnboardingInProgress() { self.onboarding.resumeSetup() }
                return
            }
            self.openSetup(at: item.resumeStep)
        }
    }

    private func openSetup(at step: OnboardingStepID) {
        programBoardOverlay.hide()
        onboarding.resumeSetup(at: step)
    }

    /// The menu bar and notch show Finish setup while a required item is
    /// unfinished or first-run setup was left with Finish later.
    var finishSetupLabel: String? {
        if isFirstRunExperienceActive || onboardingNotchOverrideActive { return nil }
        if let label = SetupGate.finishSetupLabel(for: setupReadiness.snapshot) { return label }
        return OnboardingController.sharedOnboardingInProgress() ? SetupGate.finishSetupLabel : nil
    }

    static func setupNotchPresentation(onboardingActive: Bool,
                                       permissionState: PermissionSetupNotchState?) -> NotchPresentation? {
        guard onboardingActive || permissionState != nil else { return nil }
        return NotchPresentation(
            status: .working,
            activityLabels: [],
            workingProgressLabel: nil
        )
    }

    static func onboardingNotchPresentation(active: Bool) -> NotchPresentation? {
        setupNotchPresentation(onboardingActive: active, permissionState: nil)
    }

    private static func notchActivityRunKey(repoPath: String, ticketId: String) -> String {
        "\(repoPath)|\(ticketId)"
    }

    @MainActor
    init(
        checkForUpdates: @escaping @MainActor () -> Void = {},
        updater: RelayUpdaterController? = nil,
        bundleURL: URL = Bundle.main.bundleURL,
        refreshBundledOrchestratorDaemon: @escaping () async -> OrchestratorDaemonRefreshResult = {
            await OrchestratorClient.refreshBundledOrchestratorDaemonIfIdle()
        }
    ) {
        self.checkForUpdatesAction = checkForUpdates
        self.updater = updater
        programBoardOverlay.setUpdater(updater)
        self.refreshBundledOrchestratorDaemon = refreshBundledOrchestratorDaemon
        self.refreshBundledServicesOnLaunch = RelayUpdaterController.shouldStartAutomatically(
            installerContext: nil,
            bundleURL: bundleURL
        )
        EmbeddedAgentDiagnostics.finalizeInterruptedSessionIfNeeded()
        self.config = ConfigManager.shared.load()
        do {
            if let registry = projectRegistryV2 {
                let generalTasks = try registry.ensureGeneralTasksProject()
                if assistantSessionStore.activeContext.isGeneral {
                    let token = try registry.confirmProject(projectID: generalTasks.projectID)
                    try assistantSessionStore.select(.project(token), provider: config.general.provider.rawValue,
                                                     model: config.general.model)
                }
            }
        } catch {
            NSLog("[relay-runner] could not prepare general-tasks: \(error)")
        }
        activeContext = assistantSessionStore.activeContext
        conversationID = assistantSessionStore.conversationID
        conversationHistory = assistantSessionStore.document.history
        contextSwitchMessage = assistantSessionStore.pendingContinuation?.message ?? assistantSessionStore.loadError
        if let binding = assistantSessionStore.binding(for: activeContext), binding.lifecycle == .interrupted {
            contextSwitchMessage = "Conversation restored. Start Session to reconnect \(activeContext.displayName); saved actions are not replayed."
        }
        programBoardOverlay.setGeneralContextProvider { [weak self] in self?.shownContext.isGeneral ?? true }
        programBoardOverlay.setContextPathProvider { [weak self] in self?.shownContext.repositoryPath }
        programBoardOverlay.setWorkerSizingDefaultsProvider { [weak self] in
            guard let self else { return nil }
            return TicketWriter.WorkerSizingDefaults.from(self.config.general)
        }
        // RR-445: the Workspace's one Start/End control runs the general session.
        // No working directory resolves to the general session. RR-523: it
        // starts the agent chosen from its menu.
        programBoardOverlay.setStartSessionHandler { [weak self] agent in self?.newSession(agent: agent) }
        programBoardOverlay.setEndSessionHandler { [weak self] in self?.endSession() }
        programBoardOverlay.setNoteTakerHandlers(
            start: { [weak self] projectPath in
                self?.startNoteTaker(workingDirectory: projectPath) ?? false
            },
            stop: { [weak self] in self?.stopNoteTaker() }
        )
        programBoardOverlay.setNoteRecoveryHandlers(
            offers: { [weak self] in
                await self?.interruptedMeetingNotes() ?? []
            },
            resolve: { [weak self] sessionID, resolution, transcriptionModel in
                guard let self else { throw MeetingNoteCoordinatorError.recoveryNotFound }
                return try await self.resolveInterruptedMeetingNote(
                    sessionID: sessionID,
                    resolution: resolution,
                    transcriptionModel: transcriptionModel
                )
            },
            resume: { [weak self] in
                guard let self else { throw MeetingNoteCoordinatorError.recoveryNotFound }
                return try await self.resumeRecoveredMeetingNote()
            }
        )
        programBoardOverlay.setSessionActiveProvider { [weak self] in
            self?.hasActiveSession ?? false
        }
        programBoardOverlay.setRunningSessionPathsProvider { [weak self] in
            self?.runningSessionProjectPaths ?? []
        }
        programBoardOverlay.setSessionProvider { [weak self] in
            self?.config.general.provider ?? .codex
        }
        programBoardOverlay.setChatDictation(agentChat)
        programBoardOverlay.setNoteCaptureSnapshotProvider { [weak self] in
            self?.meetingNoteSnapshot ?? MeetingNoteCoordinatorSnapshot(
                phase: .idle,
                noteID: nil,
                project: nil,
                liveHypothesisCount: 0,
                durableSegmentCount: 0,
                syncState: nil,
                errorMessage: nil
            )
        }
        programBoardOverlay.setBoardRouteResolver { [weak self] in
            guard let self else { return .unavailable }
            if let path = self.shownContext.repositoryPath {
                return .project(ProjectResolver.LinkedProject(
                    repoPath: URL(fileURLWithPath: path, isDirectory: true),
                    projectID: self.shownContext.projectID
                ))
            }
            return self.workspaceActivitySnapshot.route
        }
        programBoardOverlay.setProjectScopeProvider { [weak self] in
            self?.workspaceActivitySnapshot.projects.map(\.repoPath.path) ?? []
        }
        programBoardOverlay.setProjectManagementHandlers(
            addExisting: { [weak self] in self?.addExistingProject() },
            create: { [weak self] in self?.createProject() }
        )
        programBoardOverlay.setRequiresConfirmedProjectProvider { [weak self] in
            self?.projectRegistryV2 != nil
        }
        // RR-566: a board that can't load names unfinished setup and offers
        // Finish setup; it never runs setup itself.
        programBoardOverlay.setSetupHandlers(
            blocker: { [weak self] in
                guard let self else { return nil }
                return WorkspaceSetupBlocker.resolve(
                    self.setupReadiness.snapshot,
                    setupUnfinished: self.finishSetupLabel != nil
                )
            },
            finishSetup: { [weak self] in self?.finishSetup() }
        )
        programBoardOverlay.setProjectScopeTokenProvider { [weak self] repoPath in
            guard let registry = self?.projectRegistryV2 else { return nil }
            return try? registry.scopeToken(matching: repoPath).encodedValue
        }
        sessionRegistry.setHandlers(
            exit: { [weak self] contextID, exitCode in
                self?.embeddedTerminalDidExit(contextID: contextID, exitCode: exitCode)
            },
            ready: { [weak self] contextID in
                self?.embeddedTerminalDidBecomeReady(contextID: contextID)
            }
        )
        notchStatusController.setGlyphClickHandler { [weak self] in
            guard let self else { return }
            if !self.hasActiveSession, self.finishSetupLabel != nil {
                self.finishSetup()
            } else {
                self.toggleBoard()
            }
        }
        SetupReadinessItems.registerDefaults(
            in: setupReadiness,
            provider: { [weak self] in self?.config.general.provider ?? .codex },
            workingDirectory: { [weak self] in self?.config.general.working_directory ?? "" },
            speechModel: { [weak self] in self?.config.stt.model ?? "" },
            speechReadiness: { [weak self] in self?.setupRuntimeReadiness ?? .notStarted },
            lipReadingModel: { [lipReadingModel] in lipReadingModel }
        )
        NotchHoverDescriptor.presenter = { [weak self] descriptor in
            self?.notchStatusController.setHoverDescriptor(descriptor)
        }
        sessionWheel.refresh = { [weak self] model in self?.refreshSessionWheel(model) }
        sessionWheel.haptics.isEnabled = { [weak self] in self?.config.general.wheel_haptics ?? false }
        sessionWheel.openShortcut = { [weak self] shortcut in
            guard let self, self.allowsAppShellAccess else { return }
            if self.overlayController == nil { self.startOverlay() }
            switch shortcut {
            // Activating keeps a window raised from behind another app in
            // front once the wheel closes.
            case .workspace: self.programBoardOverlay.showWork(activating: true)
            case .noteTaker: self.programBoardOverlay.showNotes(activating: true)
            case .settings: self.programBoardOverlay.showSettings(activating: true)
            }
        }
        sessionWheel.closeWorkspace = { [weak self] in self?.programBoardOverlay.hide() }
        sessionWheel.noteAction = { [weak self] in self?.performNoteWheelAction($0) ?? false }
        // RR-614: the Workspace submenu takes the Workspace's own create paths.
        sessionWheel.workspaceAction = { [weak self] action in
            guard let self, self.allowsAppShellAccess else { return }
            if self.overlayController == nil { self.startOverlay() }
            switch action {
            case .newTicket: self.programBoardOverlay.showCreateTicket(activating: true)
            case .newProject: self.createProject()
            case .addProject: self.addExistingProject()
            }
        }
        sessionWheel.voiceInputAction = { [weak self] input in
            guard let self else { return .refused }
            return self.voiceInput.pick(input) { [weak self] in
                self?.showNoticeAfterStartup(.cameraNeeded(for: input))
            }
        }
        sessionWheel.keepAwakeAction = { [weak self] in self?.keepAwake.toggle() ?? false }
        sessionWheel.remoteModeAction = { [weak self] enabled in
            guard let self, let target = self.remoteModeTarget else { return false }
            let sent = self.sessionControlServer?.requestRemoteMode(enabled, deviceID: target.deviceID) ?? false
            if sent, enabled { self.keepAwakeForRemoteMode() }
            return sent
        }
        sessionWheel.autoPlayAction = { [weak self] in
            guard let self else { return false }
            var next = self.config
            next.tts.auto_play.toggle()
            self.saveConfig(next)
            return true
        }
        keepAwake.onStateChange = { [weak self] previous, next in self?.keepAwakeStateChanged(from: previous, to: next) }
        // RR-521: the session slot only opens Workspace on the Agents tab;
        // its submenu starts, switches to and stops the four agents.
        sessionWheel.openTerminal = { [weak self] in
            guard let self, self.allowsAppShellAccess else { return }
            if self.overlayController == nil { self.startOverlay() }
            self.programBoardOverlay.showTerminal(activating: true)
        }
        sessionWheel.agentAction = { [weak self] in self?.performAgentWheelAction($0) ?? false }
        self.updateRelaunchObserver = NotificationCenter.default.addObserver(
            forName: .relayRunnerWillRelaunchForUpdate,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.prepareForSparkleRelaunch()
        }
        self.appTerminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.keepAwake.shutdown()
        }
        refreshConfiguredWorkspaceDiscoveryIfNeeded(
            oldConfig: nil,
            newConfig: config,
            force: false
        )
        keepAwake.recoverIfNeeded()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            DispatchQueue.global(qos: .utility).async { ProcessManager.removeRetiredCustomVoiceData() }
        }
        // Watch privacy permissions continuously — macOS doesn't notify us
        // when the user grants/revokes in Settings, so we poll.
        permissions.startMonitoring()
        // Hook permission transitions: notify on revoke, auto-recover STT
        // when mic/global-event access comes back (the STT engine binds to the
        // mic + installs NSEvent monitors at start, so neither recovers
        // without a restart).
        permissions.onAskAgainAfterDenial = { [weak self] kind in
            self?.askAgainAfterDenial(kind)
        }
        permissions.onChange = { [weak self] kind, old, new in
            guard let self else { return }
            self.permissionNotifier.recordChange(kind, from: old, to: new)
            self.permissionSetupCoordinator.permissionStatusChanged(kind, status: new)
            if new == .granted && old != .granted {
                if kind == .microphone {
                    if self.sttEngine == nil {
                        self.startAwareness()
                    } else {
                        self.restartSTTForRecovery()
                    }
                } else if PermissionKind.keyMonitoringGrants.contains(kind) {
                    self.programBoardOverlay.installGlobalDismissHotkey()
                    self.restartSTTForRecovery()
                } else if kind == .camera {
                    // A downloaded TrueWhisper waits for the camera.
                    self.resumeLipReadingModel()
                }
            }
        }
        // Start awareness on next run loop tick (after app finishes launching)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.askForPermissionAfterRelaunch()
            let launchPlan = Self.launchPlan(for: self.permissions.microphone)
            if launchPlan.startsOverlay {
                // Keep Workspace routing and the no-session/Work surfaces
                // available even before STT starts.
                self.startOverlay()
            }
            // Don't touch the microphone at install/open time. Onboarding owns
            // the permission ask, and STT starts only after the grant applies.
            if launchPlan.startsAwareness {
                self.startAwareness()
            } else {
                self.statusText = launchPlan.statusText ?? self.statusText
            }
            self.resumeLipReadingModel()
            self.lipCalibration.resume()
            self.refreshSetupReadiness()
            self.onboarding.showIfNeeded()
            if launchPlan.startsAwareness { self.startAgentOnLaunch() }
            FourFingerTapMonitor.shared.onTap = { [weak self] in self?.toggleSessionWheel() }
            FourFingerTapMonitor.shared.start()
            if self.refreshBundledServicesOnLaunch {
                self.refreshBundledServicesAfterLaunch()
            }
        }
    }

    deinit {
        if let updateRelaunchObserver {
            NotificationCenter.default.removeObserver(updateRelaunchObserver)
        }
        if let appTerminationObserver {
            NotificationCenter.default.removeObserver(appTerminationObserver)
        }
        keepAwake.shutdown()
    }

    func checkForUpdates() {
        Task { @MainActor [checkForUpdatesAction] in
            checkForUpdatesAction()
        }
    }

    static func launchPlan(for microphone: PermissionStatus) -> LaunchPlan {
        if microphone == .granted {
            return LaunchPlan(startsOverlay: true, startsAwareness: true, statusText: nil)
        }
        return LaunchPlan(
            startsOverlay: true,
            startsAwareness: false,
            statusText: "Microphone permission needed"
        )
    }

    static func serviceLifecycleMessage(for result: OrchestratorDaemonRefreshResult) -> String? {
        switch result {
        case .restarted:
            return nil
        case .notInstalled:
            return nil
        case .deferredActiveRuns:
            return (
                "Bundled service refresh deferred until active orchestrator workers finish. "
                + "Quit and reopen Relay Runner after they finish."
            )
        case .failed(let message):
            return message.isEmpty
                ? "Bundled service refresh failed. Quit and reopen Relay Runner to retry."
                : "Bundled service refresh failed: \(message)"
        }
    }

    private func refreshBundledServicesAfterLaunch() {
        Task { [weak self, refreshBundledOrchestratorDaemon] in
            let result = await refreshBundledOrchestratorDaemon()
            let message = Self.serviceLifecycleMessage(for: result)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.serviceLifecycleMessage = message
                // RR-565: the launch probe may have caught the daemon mid-restart.
                self.refreshSetupReadiness()
                switch result {
                case .restarted:
                    NSLog("[RelayRunner] Bundled orchestrator daemon refreshed after app launch.")
                case .notInstalled:
                    NSLog("[RelayRunner] Bundled orchestrator refresh skipped; launch agent is not installed.")
                case .deferredActiveRuns:
                    NSLog("[RelayRunner] Bundled orchestrator refresh deferred because active workers are running.")
                case .failed(let message):
                    NSLog("[RelayRunner] Bundled orchestrator refresh failed: \(message)")
                }
            }
        }
    }

    static func setupRuntimeReadiness(
        engineStatusMessage: String?,
        engineError: String?,
        setupSucceeded: Bool = false,
        startedAt: Date?,
        now: Date = Date(),
        timeout: TimeInterval = SetupRuntimeReadiness.defaultTimeout
    ) -> SetupRuntimeReadiness {
        SetupRuntimeReadiness.resolve(
            engineStatusMessage: engineStatusMessage,
            engineError: engineError,
            setupSucceeded: setupSucceeded,
            startedAt: startedAt,
            now: now,
            timeout: timeout
        )
    }

    /// Recreate the STT engine so it re-binds to the microphone and reinstalls
    /// global key monitors. Called from `permissions.onChange` when a
    /// previously-denied permission gets granted.
    private func restartSTTForRecovery() {
        guard isRunning else { return }
        NSLog("[AppState] Permission restored — restarting STT for recovery")
        restartSTT(reason: "permission-recovery")
    }

    /// User-facing retry, e.g. from the menu's "Retry Setup" item after
    /// setupStatusFailed fired. Clears the prior error and recreates the
    /// engine so the statusMessage pipeline re-runs from scratch.
    func retrySTTSetup() {
        sttEngineError = nil
        restartSTT(reason: "user-retry")
    }

    private func restartSTT(reason: String) {
        guard !meetingNoteSnapshot.phase.ownsForeground else { return }
        sttEngine?.stop()
        startConfiguredSTT(reason: reason, failureLogPrefix: "STT restart (\(reason)) failed")
    }

    private func startConfiguredSTT(reason: String, failureLogPrefix: String) {
        guard !meetingNoteSnapshot.phase.ownsForeground else { return }
        let engine = STTEngine(config: Self.engineConfig(
            config.stt, onboardingKeepsMicrophone: onboardingKeepsMicrophone))
        engine.tutorialActive = onboardingTutorialSpeechActive
        // RR-622: with no session the 20 Hz poll is paused, so the engine
        // asks for a pass when a gesture or a recording changes its state.
        engine.onPublishedChange = { [weak self] in
            DispatchQueue.main.async { self?.wakeSTTPoll() }
        }
        sttEngine = engine
        engine.onRemoteTakeover = { [weak self] in
            Task { @MainActor in self?.remoteDeviceSession.userTookOver() }
        }
        // RR-634: a message spoken on the Mac shows in its agent's chat as
        // waiting until the agent's provider takes it.
        engine.onTranscriptDelivered = { [weak self] text, key in
            DispatchQueue.main.async {
                guard let self, let agent = self.liveAgent(spoolKey: key) ?? self.agentStatuses.first(where: \.isActive)?.agent
                else { return }
                self.agentChat.noteSpoken(text, to: agent)
            }
        }
        if remoteDeviceSession.activeDeviceID != nil { engine.suspendForRemoteDevice() }
        syncCommandCaptureOwnership()
        resetObservedTutorialSTTSerials()
        sttSetupStartedAt = Date()
        sttSetupSucceeded = false
        sttEngineError = nil
        Task { [weak self, engine] in
            do {
                try await engine.start()
                await MainActor.run { [weak self, engine] in
                    self?.completeSTTSetupIfCurrent(engine)
                }
            } catch {
                await MainActor.run { [weak self, engine] in
                    self?.failSTTSetupIfCurrent(engine, error: error)
                }
                Self.speechLog("[AppState] \(failureLogPrefix): \(error)")
            }
        }
        Self.speechLog("[AppState] STT setup started: \(reason)")
    }

    private static let speechLog = RelayUnifiedLog.sink(category: "AppState")

    private func completeSTTSetupIfCurrent(_ engine: STTEngine) {
        guard sttEngine === engine else { return }
        sttEngineError = nil
        sttSetupStartedAt = nil
        sttSetupSucceeded = true
    }

    private func failSTTSetupIfCurrent(_ engine: STTEngine, error: Error) {
        guard sttEngine === engine else { return }
        sttEngineError = "\(error)"
        sttSetupStartedAt = nil
        sttSetupSucceeded = false
    }

    /// Start STT + overlay for gesture detection. No bridge — user must
    /// start a session or run /relay-bridge manually.
    private func startAwareness() {
        guard sttEngine == nil else { return }
        if STTModelPolicy.adoptsPhononWithoutParakeet(
            for: config.stt,
            parakeetV2Cached: STTModelPreparation.hasCachedParakeetAssets(.parakeetV2)
        ) {
            var next = config
            next.stt = next.stt.applyingPhononMigration()
            persistConfig(next)
        }

        startConfiguredSTT(reason: "awareness-start", failureLogPrefix: "STT engine failed to start")
        isRunning = true
        statusText = "Ready"
        startPhononMigrationIfEligible()

        startBridgeWatchdog()

        startOverlay()
    }

    /// Explicit user recovery preserves the bridge and waits for provider exit.
    func recoverBlockedVoiceDelivery() {
        guard !userDeliveryRecoveryPending else { return }
        guard voiceSession.deliveryBlocked,
              let launch = activeSessionLaunchConfig,
              processManager.bridgeAlive(),
              let claim = ProcessManager.currentRelayClaimIdentity(),
              let commandID = claim["relay_command_id"] as? String,
              let generation = continuityRecoveryGenerationBySession[
                ContinuityRecoveryRequest.projectSessionIdentifier(
                    repositoryPath: launch.general.working_directory
                )
              ],
              let previousSessionID = ProcessManager.currentProviderSessionID()
        else {
            voiceSession.deliveryRecoveryMessage = "Session delivery blocked. Recovery ownership is unavailable; the session and queued messages were left untouched."
            return
        }
        pendingContinuityProviderReady = ContinuityProviderReadyContext(
            nativeCommandID: commandID,
            commandID: ContinuityRecoveryRequest.opaqueIdentifier(kind: "command", nativeValue: commandID),
            provider: launch.general.provider.rawValue,
            recoveryGeneration: generation,
            previousProviderSessionID: previousSessionID,
            providerSessionID: nil,
            appSessionID: nil,
            foregroundGateHandle: nil
        )
        userDeliveryRecoveryPending = true
        pendingContinuityProviderReady?.discardUnacknowledgedClaim = true
        voiceSession.deliveryRecoveryMessage = "Restart requested. Waiting for the old provider to exit; queued messages are preserved."
        if !voiceSession.requestDeliveryRecovery() {
            userDeliveryRecoveryPending = false
            pendingContinuityProviderReady = nil
            voiceSession.deliveryRecoveryMessage = "The blocked session could not be stopped. No replacement was launched; queued messages are preserved."
        }
    }

    /// End every context's session and revert to awareness mode.
    func endSession() {
        saveLiveAssistantSessions()
        pendingContextSelection = nil
        try? assistantSessionStore.cancelContinuation()
        sessionRegistry.endAll()
        resetActiveSessionState()
    }

    /// RR-396: repository paths of projects with a live embedded session.
    var runningSessionProjectPaths: [String] {
        sessionRegistry.liveContextIDs.compactMap { assistantSessionStore.document.bindings[$0]?.context.repositoryPath }
    }

    // MARK: - Agent tabs (RR-469, RR-519)

    /// One agent's tab in the Workspace terminal's tab strip.
    struct PMTab: Identifiable, Equatable {
        let id: String
        let agent: SessionAgent
        let name: String
        let isLive: Bool
        let isActive: Bool
        /// Its agent finished a turn or asked for attention while another tab was showing.
        var needsAttention = false
    }

    /// The agent tabs started in this session, in the order they started. A
    /// tab stays listed while its provider has exited, until it is stopped.
    private(set) var pmTabIDs: [String] = []

    /// RR-523: the strip lists its agents in table order, whatever order they started in.
    static func stripOrder(_ contextIDs: [String]) -> [String] {
        contextIDs.enumerated().sorted { lhs, rhs in
            let left = (SessionAgent(contextID: lhs.element) ?? .puck).order
            let right = (SessionAgent(contextID: rhs.element) ?? .puck).order
            return left != right ? left < right : lhs.offset < rhs.offset
        }.map(\.element)
    }

    var pmTabs: [PMTab] {
        Self.stripOrder(pmTabIDs).map { id in
            let live = sessionRegistry.isLive(id)
            return PMTab(id: id, agent: SessionAgent(contextID: id) ?? .puck, name: sessionLabel(contextID: id),
                         isLive: live, isActive: live && id == activeContext.id,
                         needsAttention: live && sessionRegistry.attentionContextIDs.contains(id))
        }
    }

    static let pmTabLimitMessage = EmbeddedSessionRegistry.capMessage

    /// The agents with a live session in any context.
    var runningAgents: Set<SessionAgent> {
        Set(sessionRegistry.liveContextIDs.compactMap(SessionAgent.init(contextID:)))
    }

    /// `app_status`: every agent, whether it runs and which is active.
    var agentStatuses: [SessionAgent.Status] {
        SessionAgent.statuses(liveContextIDs: sessionRegistry.liveContextIDs, activeContextID: activeContext.id)
    }

    /// Each agent's last project, for its card's "Last worked on" line.
    var agentLastProjects: [SessionAgent: String] {
        SettingsAgentPresentation.lastProjects(bindings: Array(assistantSessionStore.document.bindings.values))
    }

    /// What each agent last said it was working on, and when, for its card.
    var agentWorkDescriptions: [SessionAgent: SettingsAgentWorkDescription] {
        let document = assistantSessionStore.document
        var result: [SessionAgent: SettingsAgentWorkDescription] = [:]
        for (slug, description) in document.workDescriptions ?? [:] {
            guard let agent = SessionAgent(rawValue: slug) else { continue }
            result[agent] = SettingsAgentWorkDescription(text: description, setAt: document.workDescriptionDates?[slug])
        }
        return result
    }

    /// RR-528: when each agent's current session started in this launch, so
    /// its card can tell a description from this session from an older one.
    var agentSessionStarts: [SessionAgent: Date] = [:]

    func setRelayAppWorkingOn(_ agent: SessionAgent, _ description: String) -> String? {
        do {
            try assistantSessionStore.setWorkDescription(description, agent: agent)
            return nil
        } catch {
            return "Relay Runner could not save the description: \(error.localizedDescription)"
        }
    }

    /// RR-523: the agents the "+" menu lists: those with neither a tab in the
    /// strip nor a live session, in table order. Empty when no slot is free.
    static func agentsToAdd(tabContextIDs: [String], liveContextIDs: [String]) -> [SessionAgent] {
        let limit = EmbeddedSessionRegistry.maxConcurrentSessions
        guard liveContextIDs.count < limit, tabContextIDs.count < limit else { return [] }
        let running = Set((tabContextIDs + liveContextIDs).compactMap(SessionAgent.init(contextID:)))
        return SessionAgent.startable(running: running)
    }

    var agentsToAdd: [SessionAgent] {
        Self.agentsToAdd(tabContextIDs: pmTabIDs, liveContextIDs: sessionRegistry.liveContextIDs)
    }

    /// RR-523: Command-T asks the "+" to open its agent menu; the button
    /// clears it when the menu closes.
    var agentAddMenuRequested = false

    /// Why "+" cannot start an agent now; nil when it can.
    var pmTabUnavailableReason: String? {
        if !sessionRegistry.hasLiveSessions { return "No session" }
        if agentsToAdd.isEmpty { return SessionAgent.allRunningReason }
        if pendingSessionLaunchID != nil { return "Agent starting" }
        if meetingNoteSnapshot.phase.ownsForeground { return "Finish notes first" }
        return nil
    }

    /// A tab is named by its agent; a project other than general adds its name.
    func sessionLabel(contextID: String) -> String {
        let project = assistantSessionStore.document.bindings[contextID]?.context.displayName
            ?? AssistantSessionContext.baseID(contextID)
        let agent = (SessionAgent(contextID: contextID) ?? .puck).name
        return project == "general" ? agent : "\(agent) · \(project)"
    }

    /// Start the chosen agent beside the running ones, in the active
    /// context's project. It gets the same instructions, MCP servers and scope
    /// tokens, and its own provider session, resuming its saved conversation.
    @discardableResult
    func openPMTab(agent: SessionAgent, showsTerminal: Bool = true) -> Bool {
        guard allowsAppShellAccess, sessionRegistry.hasLiveSessions else { return false }
        return newSession(workingDirectory: activeContext.repositoryPath, showsWorkspaceOnLaunch: showsTerminal,
                          agent: agent)
    }

    /// Relay Runner starts one agent when it opens: the last active one, or
    /// Puck if none has run (user, 2026-12-15; it used to start all four).
    /// Any other agent starts when its tab, the wheel or a message picks it.
    private func startAgentOnLaunch() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              allowsAppShellAccess, permissions.microphone == .granted,
              !sessionRegistry.hasLiveSessions else { return }
        newSession(workingDirectory: activeContext.repositoryPath, showsWorkspaceOnLaunch: false,
                   agent: SessionAgent(context: activeContext))
    }

    /// RR-523: Command-T opens the "+" agent menu and starts nothing itself.
    /// With all four agents running it shows the limit message instead.
    func requestAgentAddMenu() {
        guard allowsAppShellAccess, sessionRegistry.hasLiveSessions else { return }
        guard pmTabUnavailableReason == nil else {
            if agentsToAdd.isEmpty { refusePMTab() }
            return
        }
        agentAddMenuRequested = true
    }

    private func refusePMTab() {
        contextSwitchMessage = Self.pmTabLimitMessage
        stateMachine.showProgramStatus(title: SessionAgent.allRunningReason, body: Self.pmTabLimitMessage)
        syncNotchActivitySurface()
    }

    /// Make a tab active: voice, replies and the terminal follow it. A tab
    /// whose provider exited is started again, resuming its conversation.
    @discardableResult
    func selectPMTab(_ contextID: String, showsTerminal: Bool = true) -> Bool {
        guard pmTabIDs.contains(contextID),
              let context = assistantSessionStore.document.bindings[contextID]?.context else { return false }
        if contextID == activeContext.id, sessionRegistry.isLive(contextID) {
            if showsTerminal { programBoardOverlay.showTerminal() }
            return true
        }
        if sessionRegistry.isLive(contextID), allowsAppShellAccess, !meetingNoteSnapshot.phase.ownsForeground {
            return focusLiveContext(context, showsTerminal: showsTerminal)
        }
        return newSession(workingDirectory: context.repositoryPath, showsWorkspaceOnLaunch: showsTerminal,
                          agent: SessionAgent(context: context))
    }

    /// Show a context whose session is already running. Nothing is launched,
    /// so the project is not validated again: that runs git and made every
    /// tab switch stall the Workspace for a fifth of a second.
    private func focusLiveContext(_ context: AssistantSessionContext, showsTerminal: Bool) -> Bool {
        do {
            try assistantSessionStore.select(context, provider: config.general.provider.rawValue,
                                             model: config.general.model, savingPreviousContext: true)
            publishConversationState()
        } catch {
            contextSwitchMessage = "Could not save the conversation. The existing context was retained: \(error.localizedDescription)"
            return false
        }
        contextSwitchMessage = nil
        focusTerminalPanel()
        if showsTerminal { programBoardOverlay.showTerminal() }
        return true
    }

    /// Stop a tab's agent: its provider ends and the tab leaves the strip.
    /// Its conversation is kept, so starting the agent again resumes it.
    /// Stopping the last live tab ends the session, as End does.
    func stopPMTab(_ contextID: String) {
        guard pmTabIDs.contains(contextID) else { return }
        guard sessionRegistry.liveContextIDs.contains(where: { $0 != contextID }) else {
            endSession()
            return
        }
        if sessionRegistry.isLive(contextID), let context = assistantSessionStore.document.bindings[contextID]?.context {
            cancelRecording(targeting: contextID)
            endSession(context: context)
        }
        pmTabIDs.removeAll { $0 == contextID }
        publishConversationState()
    }

    private func cancelRecording(targeting contextID: String) {
        if let key = sessionRegistry.spool(for: contextID)?.key,
           sttEngine?.recordingVoiceTargetSessionKey == key {
            sttEngine?.cancelRecording()
        }
    }

    /// The session ended: the strip empties. Every agent's binding stays,
    /// and the active context keeps its agent, so the next start resumes the
    /// most recently active agent's conversation.
    private func clearPMTabs() {
        pmTabIDs = []
        publishConversationState()
    }

    /// RR-508: start one daemon leftover cleanup pass and return at once;
    /// `deliver` gets the number of processes stopped (0 when the daemon was
    /// unreachable) on the main actor.
    @discardableResult
    static func startLeftoverCleanup(
        clean: @escaping @Sendable () async -> Int? = { await OrchestratorClient.cleanLeftovers() },
        deliver: @escaping @MainActor (Int) -> Void
    ) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            let stopped = await clean() ?? 0
            await MainActor.run { deliver(stopped) }
        }
    }

    /// The one-line notice, shown only when something was stopped.
    private func showLeftoverNotice(stopped: Int) {
        guard let notice = SessionSwitchNotice(leftoversStopped: stopped) else { return }
        showNoticeAfterStartup(notice)
    }

    /// Held back while the notch shows "Starting up..." so the notice is not
    /// hidden behind it.
    private func showNoticeAfterStartup(_ notice: SessionSwitchNotice) {
        if bridgeStartingUp {
            pendingStartupNotice = notice
        } else {
            showSessionSwitchNotice(notice)
        }
    }

    /// RR-508: at app launch, remove `/tmp/relay-sessions/<key>` folders that
    /// no live session owns. A live registry session, the spool a running
    /// bridge publishes into, and the spool of a provider that outlived the
    /// last app run are kept.
    func removeStaleSessionSpools() {
        var keys = sessionRegistry.liveSpoolKeys
        if let key = VoiceSessionSpool.bridgeTarget().key, processManager.bridgeAlive() {
            keys.insert(key)
        }
        for binding in assistantSessionStore.document.bindings.values {
            guard let transport = binding.transportSessionID, !transport.isEmpty,
                  let process = binding.managedProcess,
                  [.matching, .unknown].contains(process.state()) else { continue }
            if let key = VoiceSessionSpool(key: transport).key { keys.insert(key) }
        }
        let removed = VoiceSessionSpool.removeStale(keeping: keys)
        if !removed.isEmpty {
            NSLog("[AppState] removed \(removed.count) stale session folder(s) from \(VoiceSessionSpool.rootDirectory)")
        }
    }

    private func showSessionSwitchNotice(_ notice: SessionSwitchNotice?) {
        guard let notice else { return }
        sessionSwitchNoticeExpiry?.cancel()
        sessionSwitchNotice = notice
        syncNotchActivitySurface()
        let expiry = DispatchWorkItem { [weak self] in
            self?.sessionSwitchNotice = nil
            self?.syncNotchActivitySurface()
            self?.showPersonalLipReaderNotice()
        }
        sessionSwitchNoticeExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + notice.duration, execute: expiry)
    }

    /// RR-394: end only `context`'s session, PTY and spool. Other contexts keep
    /// running; the shared bridge stops only with the last live session.
    func endSession(context: AssistantSessionContext) {
        guard sessionRegistry.liveContextIDs.contains(where: { $0 != context.id }) else {
            endSession()
            return
        }
        saveAssistantSession(lifecycle: .saved, context: context)
        if pendingContextSelection == context { pendingContextSelection = nil }
        let bridgeTargetsContext = context.id == voiceContextID
        let retainedSpool = sessionRegistry.end(contextID: context.id, retainingSpool: bridgeTargetsContext)
        if context == activeContext { focusNextLiveContext() }
        if bridgeTargetsContext { retargetVoiceBridge(releasing: retainedSpool) }
        refreshWorkspaceActivity(invalidateRoute: true)
    }

    /// The bridge published into an ended context's spool: relaunch it into a
    /// live context's spool, and only then remove the ended spool.
    private func retargetVoiceBridge(releasing endedSpool: VoiceSessionSpool?) {
        let live = sessionRegistry.liveContextIDs
        let targetID = live.contains(activeContext.id) ? activeContext.id : live.first
        guard let targetID,
              let binding = assistantSessionStore.document.bindings[targetID],
              let spool = sessionRegistry.spool(for: targetID) else {
            voiceContextID = nil
            endedSpool?.remove()
            return
        }
        voiceContextID = targetID
        // RR-398: a running bridge moves with `__FOCUS__` and keeps its pid. It
        // hands the ended spool's queued command over before the spool goes.
        if processManager.bridgeAlive(), syncVoiceFocus(force: true) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.endedSpoolHandoffGrace) {
                endedSpool?.remove()
            }
            return
        }
        sentVoiceFocus = []
        let sessionID = ContinuityRecoveryRequest.projectSessionIdentifier(
            repositoryPath: binding.context.workingDirectory
        )
        let recoveryContext = ProcessManager.BridgeRecoveryContext(
            workingDirectory: binding.context.workingDirectory,
            provider: binding.provider,
            recoveryGeneration: continuityRecoveryGenerationBySession[sessionID],
            sessionScope: binding.context.kind.rawValue,
            generalFilesRoot: AssistantSessionStore.filesDirectory.path,
            preservesContextAuthorization: true,
            spoolDirectory: spool.directory,
            appOwnedSession: !spool.isLegacy
        )
        bridgeRecoveryInFlight = true
        NSLog("[AppState] Retargeting voice bridge to \(recoveryContext.workingDirectory)")
        let processManager = self.processManager
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let retargeted = processManager.relaunchBridgeDaemon(
                context: recoveryContext,
                suppressStartupGreeting: true
            )
            DispatchQueue.main.async { [weak self] in
                endedSpool?.remove()
                guard let self else { return }
                self.bridgeRecoveryInFlight = false
                self.bridgeAliveCache = retargeted
                guard !retargeted, !self.processManager.bridgeStopRequested() else { return }
                self.statusText = "Voice bridge unavailable"
                self.stateMachine.showProgramStatus(
                    title: "Voice unavailable",
                    body: "Relay Runner could not move voice to the remaining session. Restart that session before speaking again."
                )
                self.syncNotchActivitySurface()
                NSLog("[AppState] Voice bridge retarget failed")
            }
        }
    }

    static let endedSpoolHandoffGrace: TimeInterval = 2

    /// RR-398: point the shared voice bridge at the focused live session
    /// without relaunching it. Every live session is registered, one datagram
    /// each with the focused one last, so the bridge can prune ended sessions;
    /// the next recording is stamped with the focused session's key.
    @discardableResult
    private func syncVoiceFocus(force: Bool = false) -> Bool {
        let live = sessionRegistry.liveContextIDs.filter { sessionRegistry.spool(for: $0)?.key != nil }
        guard let focusedID = [activeContext.id, voiceContextID].compactMap({ $0 }).first(where: live.contains)
                ?? live.first,
              let focusedKey = sessionRegistry.spool(for: focusedID)?.key else { return false }
        voiceContextID = focusedID
        sttEngine?.voiceTargetSessionKey = focusedKey
        let liveKeys = live.compactMap { sessionRegistry.spool(for: $0)?.key }
        let messages = (live.filter { $0 != focusedID } + [focusedID]).compactMap { contextID -> String? in
            guard let binding = assistantSessionStore.document.bindings[contextID],
                  let spool = sessionRegistry.spool(for: contextID), let key = spool.key else { return nil }
            let owner = continuationDestinationOwners[contextID] ?? [:]
            let sessionID = ContinuityRecoveryRequest.projectSessionIdentifier(
                repositoryPath: binding.context.workingDirectory
            )
            return Self.voiceFocusMessage(
                sessionKey: key,
                provider: owner["provider"] ?? binding.provider,
                providerSessionID: owner["provider_session_id"] ?? "",
                workingDirectory: binding.context.workingDirectory,
                spoolDirectory: spool.directory,
                appSessionID: owner["app_session_id"] ?? "",
                // The session's own launch generation first: sessions sharing a
                // repository share the per-repository entry, and the newest
                // launch would otherwise re-own the others' turns.
                recoveryGeneration: owner["recovery_generation"].flatMap { $0.isEmpty ? nil : $0 }
                    ?? continuityRecoveryGenerationBySession[sessionID] ?? "",
                projectName: sessionLabel(contextID: contextID),
                focus: contextID == focusedID,
                liveSessionKeys: liveKeys,
                ready: contextProviderReady(contextID)
            )
        }
        guard force || messages != sentVoiceFocus else { return true }
        var delivered = true
        for message in messages where !SocketClient.bridgeSend(message) { delivered = false }
        sentVoiceFocus = delivered ? messages : []
        return delivered
    }

    /// One `__FOCUS__` control datagram for the shared voice bridge.
    static func voiceFocusMessage(
        sessionKey: String,
        provider: String,
        providerSessionID: String,
        workingDirectory: String,
        spoolDirectory: String,
        appSessionID: String,
        recoveryGeneration: String,
        projectName: String,
        focus: Bool,
        liveSessionKeys: [String],
        ready: Bool = true
    ) -> String? {
        var payload: [String: Any] = [
            "session_key": sessionKey,
            "provider": provider,
            "provider_session_id": providerSessionID,
            "cwd": workingDirectory,
            "spool_dir": spoolDirectory,
            "app_session_id": appSessionID,
            "recovery_generation": recoveryGeneration,
            "project_name": projectName,
            "focus": focus,
            "live_session_keys": liveSessionKeys,
        ]
        // RR-534: a session still starting says so; the bridge holds a phone
        // message addressed to its agent until it is ready.
        if !ready { payload["ready"] = false }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return "__FOCUS__:" + json
    }

    /// The project a recording is delivered to, shown while several sessions
    /// share the bridge.
    private var listeningVoiceTargetName: String? {
        let live = sessionRegistry.liveContextIDs
        guard live.count > 1, let sttEngine else { return nil }
        let key = sttEngine.isRecording
            ? sttEngine.recordingVoiceTargetSessionKey
            : sttEngine.voiceTargetSessionKey
        let contextID = live.first { key != nil && sessionRegistry.spool(for: $0)?.key == key } ?? voiceContextID
        return contextID.map(sessionLabel(contextID:))
    }

    /// The project whose reply is playing, shown while several sessions share
    /// the bridge. Unknown or missing session keys show plain "Playing".
    private var playingVoiceTargetName: String? {
        playbackTargetName(
            sessionKey: stateMachine.speechPresentation?.sessionKey,
            liveContextIDs: sessionRegistry.liveContextIDs,
            spoolKey: { [sessionRegistry] in sessionRegistry.spool(for: $0)?.key },
            displayName: { [weak self] in self?.sessionLabel(contextID: $0) }
        )
    }

    /// Save the focused context and every other context with a live session.
    private func saveLiveAssistantSessions() {
        for contextID in sessionRegistry.liveContextIDs where contextID != activeContext.id {
            if let context = assistantSessionStore.document.bindings[contextID]?.context {
                saveAssistantSession(lifecycle: .saved, context: context)
            }
        }
        saveAssistantSession(lifecycle: .saved)
    }

    /// After the focused context ends, show another live context's session.
    private func focusNextLiveContext() {
        guard let contextID = sessionRegistry.liveContextIDs.first,
              let binding = assistantSessionStore.document.bindings[contextID] else { return }
        do {
            try assistantSessionStore.select(binding.context, provider: binding.provider, model: binding.model)
            publishConversationState()
        } catch {
            contextSwitchMessage = "Could not save the conversation: \(error.localizedDescription)"
        }
    }

    /// Ends the existing work session, then starts project-independent note capture.
    @discardableResult
    func startNoteTaker(workingDirectory: String? = nil) -> Bool {
        guard allowsAppShellAccess else { return false }
        guard !meetingNoteSnapshot.phase.ownsForeground
                || meetingNoteSnapshot.phase == .error else { return true }
        guard let context = meetingNoteProjectContext(workingDirectory: workingDirectory) else {
            return false
        }

        meetingNoteTransitionID &+= 1
        let transitionID = meetingNoteTransitionID
        meetingNoteSnapshot = MeetingNoteCoordinatorSnapshot(
            phase: .preparing,
            noteID: nil,
            project: context.binding,
            liveHypothesisCount: 0,
            durableSegmentCount: 0,
            syncState: nil,
            errorMessage: nil
        )
        syncNotchActivitySurface()

        // End Session is the single work-mode teardown owner. Stopping the
        // awareness engine also removes its ordinary Caps Lock route before
        // note capture reads the actual key state.
        endSession()
        sttEngine?.stop()
        sttEngine = nil
        sttSetupStartedAt = nil
        sttSetupSucceeded = false
        stopMeetingNoteOptionGesture()
        startMeetingNoteOptionGesture()

        let coordinator = meetingNoteCoordinator ?? makeMeetingNoteCoordinator()
        meetingNoteCoordinator = coordinator
        let task = Task { @MainActor [weak self] () throws -> MeetingNoteCoordinatorSnapshot in
            guard let self else { throw MeetingNoteForegroundTransitionError.teardownTimedOut }
            try await self.waitForWorkSessionTeardownBeforeNote()
            return try await coordinator.start(
                project: context.binding,
                projectScopeToken: context.scopeToken,
                initiallyPaused: false
            )
        }
        meetingNoteStartTask = task
        Task { [weak self] in
            do {
                let snapshot = try await task.value
                await MainActor.run { [weak self] in
                    guard let self, transitionID == self.meetingNoteTransitionID else { return }
                    self.meetingNoteStartTask = nil
                    self.applyMeetingNoteSnapshot(snapshot)
                    self.startMeetingNoteOptionGesture()
                }
            } catch {
                let currentSnapshot = await coordinator.snapshot()
                let failureSnapshot: MeetingNoteCoordinatorSnapshot
                if currentSnapshot.phase == .idle {
                    failureSnapshot = MeetingNoteCoordinatorSnapshot(
                        phase: .error,
                        noteID: nil,
                        project: context.binding,
                        liveHypothesisCount: 0,
                        durableSegmentCount: 0,
                        syncState: nil,
                        errorMessage: error.localizedDescription
                    )
                } else {
                    failureSnapshot = currentSnapshot
                }
                await MainActor.run { [weak self] in
                    guard let self, transitionID == self.meetingNoteTransitionID else { return }
                    self.meetingNoteStartTask = nil
                    self.applyMeetingNoteSnapshot(failureSnapshot)
                    self.startMeetingNoteOptionGesture()
                }
            }
        }
        return true
    }

    private func waitForWorkSessionTeardownBeforeNote() async throws {
        let deadline = Date().addingTimeInterval(5)
        while sessionRegistry.hasLiveSessions || processManager.bridgeAlive() {
            guard Date() < deadline else {
                throw MeetingNoteForegroundTransitionError.teardownTimedOut
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Explicit note teardown without launching a provider. A successful save
    /// restores ordinary awareness/Caps Lock routing; failure leaves recovery
    /// ownership intact and does not restart the microphone.
    func stopNoteTaker() {
        if meetingNoteSnapshot.phase == .cancelling {
            cancelNoteTaker()
            return
        }
        guard let coordinator = meetingNoteCoordinator,
              meetingNoteSnapshot.phase.ownsForeground else { return }
        let pendingStartTask = meetingNoteStartTask
        let pendingRecoveryTask = meetingNoteRecoveryTask
        meetingNoteTransitionID &+= 1
        let transitionID = meetingNoteTransitionID
        stopMeetingNoteOptionGesture()
        applyMeetingNoteSnapshot(Self.stoppingMeetingNoteSnapshot(from: meetingNoteSnapshot))
        startMeetingNoteOptionGesture()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let startTask = pendingStartTask {
                    _ = try await startTask.value
                }
                if let recoveryTask = pendingRecoveryTask {
                    _ = try await recoveryTask.value
                }
                let snapshot = try await coordinator.stop()
                guard transitionID == self.meetingNoteTransitionID else { return }
                self.applyMeetingNoteSnapshot(snapshot)
                self.restoreOrdinaryAwarenessAfterNote()
            } catch {
                let snapshot = await coordinator.snapshot()
                guard transitionID == self.meetingNoteTransitionID else { return }
                self.meetingNoteRecoveryTask = nil
                self.applyMeetingNoteSnapshot(snapshot)
            }
        }
    }

    private func cancelNoteTaker() {
        guard let coordinator = meetingNoteCoordinator,
              SessionWheelNoteAction.cancel.isEnabled(for: meetingNoteSnapshot.phase) else { return }
        meetingNoteTransitionID &+= 1
        let transitionID = meetingNoteTransitionID
        stopMeetingNoteOptionGesture()
        applyMeetingNoteSnapshot(MeetingNoteCoordinatorSnapshot(
            phase: .cancelling, noteID: meetingNoteSnapshot.noteID,
            project: meetingNoteSnapshot.project, liveHypothesisCount: 0,
            durableSegmentCount: meetingNoteSnapshot.durableSegmentCount,
            syncState: meetingNoteSnapshot.syncState, errorMessage: nil
        ))
        startMeetingNoteOptionGesture()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await coordinator.cancel()
                guard transitionID == self.meetingNoteTransitionID else { return }
                self.applyMeetingNoteSnapshot(snapshot)
                self.restoreOrdinaryAwarenessAfterNote()
            } catch {
                let snapshot = await coordinator.snapshot()
                guard transitionID == self.meetingNoteTransitionID else { return }
                self.applyMeetingNoteSnapshot(snapshot)
                self.sessionWheel.model.notice = "Could not cancel the note. Try Cancel again."
            }
        }
    }

    func interruptedMeetingNotes() async -> [MeetingNoteRecoveryOffer] {
        let coordinator = meetingNoteCoordinator ?? makeMeetingNoteCoordinator()
        if meetingNoteCoordinator == nil { meetingNoteCoordinator = coordinator }
        return (try? await coordinator.recoveryOffers()) ?? []
    }

    @discardableResult
    func resolveInterruptedMeetingNote(
        sessionID: String,
        resolution: MeetingNoteRecoveryResolution,
        transcriptionModel: STTModel? = nil
    ) async throws -> MeetingNoteCoordinatorSnapshot {
        guard meetingNoteRecoveryTask == nil else {
            throw MeetingNoteCoordinatorError.foregroundBusy
        }
        let coordinator = meetingNoteCoordinator ?? makeMeetingNoteCoordinator()
        meetingNoteCoordinator = coordinator
        meetingNoteTransitionID &+= 1
        let transitionID = meetingNoteTransitionID
        stopMeetingNoteOptionGesture()
        let reservedSnapshot = MeetingNoteCoordinatorSnapshot(
            phase: .preparing,
            noteID: nil,
            project: nil,
            liveHypothesisCount: 0,
            durableSegmentCount: 0,
            syncState: nil,
            errorMessage: nil
        )
        applyMeetingNoteSnapshot(reservedSnapshot)
        endSession()
        sttEngine?.stop()
        sttEngine = nil
        startMeetingNoteOptionGesture()

        let task = Task { @MainActor [weak self] () throws -> MeetingNoteCoordinatorSnapshot in
            guard let self else {
                throw MeetingNoteForegroundTransitionError.teardownTimedOut
            }
            let offer = try await coordinator.recoveryOffers().first {
                $0.sessionID == sessionID
            }
            guard let offer,
                  let context = (offer.project.expectedProjectID == "global-notes"
                    ? self.meetingNoteProjectContext(workingDirectory: nil)
                    : self.legacyMeetingNoteProjectContext(workingDirectory: offer.project.repositoryPath)),
                  context.binding.repositoryPath == offer.project.repositoryPath,
                  context.binding.expectedProjectID == offer.project.expectedProjectID else {
                throw MeetingNoteCoordinatorError.projectIdentityChanged
            }

            try await self.waitForWorkSessionTeardownBeforeNote()
            return try await coordinator.resolveRecovery(
                sessionID: sessionID,
                projectScopeToken: context.scopeToken,
                resolution: resolution,
                transcriptionModel: transcriptionModel
            )
        }
        meetingNoteRecoveryTask = task

        do {
            let snapshot = try await task.value
            guard transitionID == meetingNoteTransitionID else { return snapshot }
            meetingNoteRecoveryTask = nil
            applyMeetingNoteSnapshot(snapshot)
            if snapshot.phase == .paused {
                startMeetingNoteOptionGesture()
            } else if snapshot.phase == .saved || snapshot.phase == .idle {
                restoreOrdinaryAwarenessAfterNote()
            }
            return snapshot
        } catch {
            guard transitionID == meetingNoteTransitionID else { throw error }
            meetingNoteRecoveryTask = nil
            let snapshot = await coordinator.snapshot()
            if snapshot.phase == .idle || snapshot.phase == .saved {
                applyMeetingNoteSnapshot(MeetingNoteCoordinatorSnapshot(
                    phase: .error,
                    noteID: reservedSnapshot.noteID,
                    project: reservedSnapshot.project,
                    liveHypothesisCount: reservedSnapshot.liveHypothesisCount,
                    durableSegmentCount: reservedSnapshot.durableSegmentCount,
                    syncState: reservedSnapshot.syncState,
                    errorMessage: error.localizedDescription
                ))
            } else {
                applyMeetingNoteSnapshot(snapshot)
            }
            startMeetingNoteOptionGesture()
            throw error
        }
    }

    @discardableResult
    func resumeRecoveredMeetingNote() async throws -> MeetingNoteCoordinatorSnapshot {
        guard let coordinator = meetingNoteCoordinator else {
            throw MeetingNoteCoordinatorError.captureUnavailable
        }
        let snapshot = try await coordinator.resumeRecoveredCapture()
        applyMeetingNoteSnapshot(snapshot)
        startMeetingNoteOptionGesture()
        return snapshot
    }

    private func meetingNoteProjectContext(
        workingDirectory: String?
    ) -> (binding: MeetingNoteProjectBinding, scopeToken: String?)? {
        return (
            MeetingNoteProjectBinding(
                repositoryPath: GlobalNoteStore.repositoryPath,
                expectedProjectID: "global-notes",
                provider: config.general.provider.rawValue
            ),
            nil
        )
    }

    private func legacyMeetingNoteProjectContext(
        workingDirectory: String?
    ) -> (binding: MeetingNoteProjectBinding, scopeToken: String?)? {
        let requested = (workingDirectory ?? config.general.working_directory)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requested.isEmpty else {
            surfaceProjectScopeFailure("Select an available project in Workspace before taking notes.")
            return nil
        }
        if let projectRegistryV2 {
            do {
                let token = try projectRegistryV2.confirmProject(matching: requested)
                guard projectRegistryV2.validateScopeToken(token).isValid else {
                    throw ProjectRegistryV2Service.ServiceError.staleScope(token.projectID)
                }
                return (
                    MeetingNoteProjectBinding(
                        repositoryPath: token.repositoryPath,
                        expectedProjectID: token.projectID,
                        provider: config.general.provider.rawValue
                    ),
                    token.encodedValue
                )
            } catch {
                surfaceProjectScopeFailure(String(describing: error))
                return nil
            }
        }
        return (
            MeetingNoteProjectBinding(
                repositoryPath: WorkspaceFolder.url(from: requested).path,
                expectedProjectID: nil,
                provider: config.general.provider.rawValue
            ),
            nil
        )
    }

    private func applyMeetingNoteSnapshot(_ snapshot: MeetingNoteCoordinatorSnapshot) {
        meetingNoteSnapshot = snapshot
        syncNoteRecording()
        sessionWheel.model.notePhase = snapshot.phase
        if snapshot.phase.ownsForeground {
            meetingNoteOptionGesture?.setOptionEnabled(
                snapshot.phase == .recording || snapshot.phase == .paused
            )
        } else {
            stopMeetingNoteOptionGesture()
        }
        statusText = switch snapshot.phase {
        case .recording: snapshot.captureStatusMessage ?? "Taking notes"
        case .paused: "Notes paused"
        case .preparing: "Preparing notes"
        case .transcribing: "Transcribing notes"
        case .stopping: snapshot.captureInterrupted ? "Recording interrupted" : "Saving notes"
        case .cancelling: snapshot.errorMessage == nil ? "Cancelling note" : "Note cancellation failed"
        case .saved: "Note saved"
        case .interrupted: "Note interrupted"
        case .error: snapshot.captureInterrupted ? "Recording interrupted" : "Note save failed"
        case .idle: "Ready"
        }
        syncNotchActivitySurface()
    }

    /// RR-673: tells the speech service, through the bridge, and the phones
    /// when a note starts and ends, so nothing is heard while it records. A
    /// bridge that just started knows nothing of it yet.
    private func syncNoteRecording(bridgeRestarted: Bool = false) {
        let recording = meetingNoteSnapshot.phase.isRecordingNote
        if recording != noteRecordingShown {
            noteRecordingShown = recording
            sessionControlServer?.pushChangedState()
        }
        guard recording != noteRecordingSent || (bridgeRestarted && recording) else { return }
        // Without a bridge nothing speaks, and the next one is told when it is up.
        noteRecordingSent = SocketClient.bridgeSend(Self.noteRecordingMessage(recording)) && recording
    }

    static func noteRecordingMessage(_ recording: Bool) -> String {
        "__NOTE_RECORDING__:{\"recording\":\(recording)}"
    }

    static func stoppingMeetingNoteSnapshot(
        from snapshot: MeetingNoteCoordinatorSnapshot
    ) -> MeetingNoteCoordinatorSnapshot {
        // Stop transcribes the recording before it saves the note.
        MeetingNoteCoordinatorSnapshot(
            phase: .transcribing,
            noteID: snapshot.noteID,
            project: snapshot.project,
            liveHypothesisCount: snapshot.liveHypothesisCount,
            durableSegmentCount: snapshot.durableSegmentCount,
            syncState: snapshot.syncState,
            errorMessage: nil
        )
    }

    private func makeMeetingNoteCoordinator() -> MeetingNoteCoordinator {
        let notificationID = UUID()
        meetingNoteCoordinatorNotificationID = notificationID
        return MeetingNoteCoordinator.live(
            modelName: config.stt.model,
            snapshotSink: { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.meetingNoteCoordinatorNotificationID == notificationID,
                          self.meetingNoteSnapshot.phase.ownsForeground,
                          self.meetingNoteSnapshot.phase != .cancelling || snapshot.phase == .cancelling,
                          self.meetingNoteSnapshot.project == snapshot.project,
                          self.meetingNoteSnapshot.noteID == nil
                            || self.meetingNoteSnapshot.noteID == snapshot.noteID else { return }
                    self.applyMeetingNoteSnapshot(snapshot)
                }
            },
            scopeTokenRefresher: { [weak self] project in
                guard let self, let registry = self.projectRegistryV2 else {
                    throw MeetingNoteCoordinatorError.projectIdentityChanged
                }
                return try MeetingNoteProjectScopeResolver.renewedToken(
                    for: project,
                    registry: registry
                )
            }
        )
    }

    private func startMeetingNoteOptionGesture() {
        stopMeetingNoteOptionGesture()
        guard meetingNoteSnapshot.phase.ownsForeground, sttEngine == nil else {
            return
        }
        let transitionID = meetingNoteTransitionID
        let gestureGeneration = meetingNoteGestureGeneration
        let gesture = NoteOptionGesture(onToggle: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, transitionID == self.meetingNoteTransitionID,
                      gestureGeneration == self.meetingNoteGestureGeneration,
                      self.meetingNoteSnapshot.phase == .recording
                        || self.meetingNoteSnapshot.phase == .paused,
                      let coordinator = self.meetingNoteCoordinator else { return }
                await coordinator.togglePause()
            }
        }, onWorkspaceToggle: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, transitionID == self.meetingNoteTransitionID,
                      gestureGeneration == self.meetingNoteGestureGeneration,
                      self.meetingNoteSnapshot.phase.ownsForeground else { return }
                _ = self.toggleBoard(recognizedAt: CACurrentMediaTime())
            }
        })
        gesture.setOptionEnabled(
            meetingNoteSnapshot.phase == .recording || meetingNoteSnapshot.phase == .paused
        )
        meetingNoteOptionGesture = gesture
    }

    private func stopMeetingNoteOptionGesture() {
        meetingNoteGestureGeneration &+= 1
        meetingNoteOptionGesture?.stop()
        meetingNoteOptionGesture = nil
    }

    private func restoreOrdinaryAwarenessAfterNote() {
        stopMeetingNoteOptionGesture()
        meetingNoteCoordinator = nil
        meetingNoteCoordinatorNotificationID = nil
        meetingNoteStartTask = nil
        meetingNoteRecoveryTask = nil
        guard permissions.microphone == .granted, sttEngine == nil else { return }
        startConfiguredSTT(
            reason: "note-teardown",
            failureLogPrefix: "STT restart after note teardown failed"
        )
    }

    private func embeddedTerminalDidExit(contextID: String, exitCode: Int32?) {
        // RR-565: a provider that stopped before it was ready never greets.
        startupGreetings.drop(contextID: contextID)
        // RR-394: an exit marks only its own context. The shared voice state
        // resets only when the bridge's session exits and none remain live.
        let exitedContext = assistantSessionStore.document.bindings[contextID]?.context
        if let exitedContext {
            saveAssistantSession(lifecycle: .interrupted, context: exitedContext)
        }
        // A provider that exits during startup while resuming has refused that conversation
        // (Claude: "No conversation found"). Forget it, so this context starts fresh instead
        // of failing the same way on every start.
        var refusedResume: AssistantSessionContext?
        if resumingContextIDs.remove(contextID) != nil, let exitedContext,
           sessionRegistry.sessions[contextID]?.providerExitedBeforeReadiness == true {
            do {
                try assistantSessionStore.forgetNativeSession(context: exitedContext)
                refusedResume = exitedContext
                NSLog("[AppState] Provider refused to resume the saved conversation for \(contextID); forgot it")
            } catch {
                contextSwitchMessage = "Conversation could not be saved: \(error.localizedDescription)"
            }
        }
        if contextID != voiceContextID, sessionRegistry.hasLiveSessions { return }
        if userDeliveryRecoveryPending {
            userDeliveryRecoveryPending = false
            if let launch = activeSessionLaunchConfig,
               let context = pendingContinuityProviderReady {
                let started = newSession(
                    workingDirectory: launch.general.working_directory,
                    suppressesStartupGreeting: true,
                    recoveryGeneration: context.recoveryGeneration,
                    preservesVoiceBridge: true,
                    agent: exitedContext.map(SessionAgent.init(context:))
                        ?? SessionAgent(context: assistantSessionStore.activeContext)
                )
                if !started {
                    stateMachine.showProgramStatus(
                        title: "Session recovery could not start",
                        body: "The old provider has exited. The voice bridge and queued messages were retained; review the session launch error before trying again."
                    )
                }
            }
            return
        }
        if sessionRegistry.hasLiveSessions { return }
        let earlyFailureMessage: String?
        if case .failed(let message) = sessionRegistry.sessions[contextID]?.phase {
            earlyFailureMessage = message
        } else {
            earlyFailureMessage = nil
        }
        resetActiveSessionState()
        // Retry once with a new conversation; a fresh launch never resumes, so this can't loop.
        if let refusedResume, newSession(workingDirectory: refusedResume.repositoryPath,
                                         agent: SessionAgent(context: refusedResume)) { return }
        if let earlyFailureMessage {
            statusText = "Session failed before provider readiness"
            stateMachine.showProgramStatus(
                title: "Session failed before provider readiness",
                body: earlyFailureMessage
            )
            syncNotchActivitySurface()
            NSLog("[AppState] Embedded provider exited before readiness code=\(exitCode.map(String.init) ?? "unknown")")
        }
    }

    private func resetActiveSessionState() {
        pendingSessionLaunchID = nil
        voiceContextID = nil
        userDeliveryRecoveryPending = false
        processManager.killBridge(stopRequested: true)
        menuSessionActive = false
        activeSessionLaunchConfig = nil
        activeSessionProjectScopeToken = nil
        projectScopeCoordinator.cancel()
        bridgeAliveCache = false
        bridgeRecoveryInFlight = false
        sessionBridgeSeen = false
        activeSessionSuppressesStartupGreeting = false
        sessionStartTime = .distantPast
        wizardShownForCurrentBridgeSession = false
        statusText = "Ready"
        // Bridge events (processing/speaking/messageWaiting) are sticky on the
        // state machine — without an explicit reset, killing the bridge mid-
        // response leaves the overlay parked on the last state forever.
        // Cancel any in-flight recording too, so the mic indicator clears.
        sttEngine?.cancelRecording()
        stateMachine.reset()
        // RR-519: the session ended; its agents' conversations are kept.
        clearPMTabs()
        refreshWorkspaceActivity(invalidateRoute: true)
    }

    /// Full shutdown (for app quit).
    func stopServices() {
        sessionWheel.dismiss()
        FourFingerTapMonitor.shared.stop()
        saveLiveAssistantSessions()
        pendingSessionLaunchID = nil
        stopMeetingNoteOptionGesture()
        guard isRunning else {
            workspaceDiscoveryTask?.cancel()
            workspaceDiscoveryTask = nil
            cancelWorkspaceActivityRefresh(invalidate: true)
            keepAwake.shutdown()
            return
        }
        stopBridgeWatchdog()
        sessionRegistry.shutdownAll()
        menuSessionActive = false
        activeSessionLaunchConfig = nil
        activeSessionProjectScopeToken = nil
        projectScopeCoordinator.cancel()
        bridgeRecoveryInFlight = false
        sessionBridgeSeen = false
        activeSessionSuppressesStartupGreeting = false
        stopOverlay()
        sttEngine?.stop()
        sttEngine = nil
        sttSetupStartedAt = nil
        sttSetupSucceeded = false
        sttEngineError = nil
        processManager.stopServices()
        isRunning = false
        statusText = "Idle"
        workspaceDiscoveryTask?.cancel()
        workspaceDiscoveryTask = nil
        cancelWorkspaceActivityRefresh(invalidate: true)
        keepAwake.shutdown()
    }

    func prepareForSparkleRelaunch() {
        sessionWheel.dismiss()
        FourFingerTapMonitor.shared.stop()
        saveLiveAssistantSessions()
        pendingSessionLaunchID = nil
        workspaceDiscoveryTask?.cancel()
        workspaceDiscoveryTask = nil
        cancelWorkspaceActivityRefresh(invalidate: true)
        keepAwake.shutdown()
        bridgeRecoverySuppressedForUpdate = true
        stopBridgeWatchdog()
        sessionRegistry.shutdownAll()
        menuSessionActive = false
        activeSessionLaunchConfig = nil
        activeSessionProjectScopeToken = nil
        projectScopeCoordinator.cancel()
        bridgeAliveCache = false
        bridgeRecoveryInFlight = false
        sessionBridgeSeen = false
        activeSessionSuppressesStartupGreeting = false
        statusText = "Updating"
        sttEngine?.cancelRecording()
        sttSetupStartedAt = nil
        sttSetupSucceeded = false
        processManager.stopServicesForBundleReplacement()
    }

    /// RR-522: an agent's setting this save did not change keeps what is on
    /// disk, so a change made by voice or `relay-work-style` since the app
    /// last read it is not written over.
    static func agentsToSave(_ saving: AgentsConfig, previous: AgentsConfig, onDisk: AgentsConfig) -> AgentsConfig {
        var result = saving
        for agent in SessionAgent.allCases where saving[agent] == previous[agent] {
            result[agent] = onDisk[agent]
        }
        return result
    }

    /// RR-522: sets one agent's work style through the Settings save path.
    func setWorkStyle(_ style: ProjectWorkStyle, for agent: SessionAgent) {
        var next = config
        next.agents[agent].work_style = style
        saveConfig(next)
    }

    /// RR-522: picks up agent settings changed by voice or `relay-work-style`.
    func reloadAgentSettings() {
        if let agents = configManager.loadAgents(), agents != config.agents { config.agents = agents }
    }

    /// Saves a user edit (Settings or onboarding). A model change is recorded
    /// against the Phonon migration so relaunch or an OS upgrade never
    /// re-overrides an explicit choice or rollback. Returns the error when
    /// `config.toml` could not be written, so Settings can show it.
    @discardableResult
    func saveConfig(_ newConfig: AppConfig, forceWorkspaceDiscovery: Bool = false) -> Error? {
        var newConfig = newConfig
        newConfig.stt = newConfig.stt.recordingUserModelChange(from: config.stt)
        return persistConfig(newConfig, forceWorkspaceDiscovery: forceWorkspaceDiscovery)
    }

    private func startPhononMigrationIfEligible() {
        if phononMigration == nil {
            phononMigration = STTPhononMigration(environment: .init(
                prepare: { model, progress in
                    let manager = try await STTModelPreparation.shared.prepareManager(for: model) { phase in
                        progress(phase.statusText(for: model))
                    }
                    await manager.cleanup()
                },
                currentConfig: { [weak self] in self?.config.stt ?? SttConfig() },
                isIdle: { [weak self] in self?.sttModelSwitchIsIdle ?? false },
                apply: { [weak self] stt in
                    guard let self else { return }
                    var next = self.config
                    next.stt = stt
                    self.persistConfig(next)
                },
                removeSupersededModel: { model in
                    await STTModelPreparation.shared.removeCachedAssets(for: model)
                }
            ))
        }
        phononMigration?.startIfEligible()
    }

    /// No command capture or Note Taker session (including a pending start or
    /// recovery tail) owns a model, so a model switch cannot cut one off.
    private var sttModelSwitchIsIdle: Bool {
        Self.sttModelSwitchIsIdle(
            commandRecording: sttEngine?.isRecording == true,
            notePhase: meetingNoteSnapshot.phase,
            noteStartPending: meetingNoteStartTask != nil,
            noteRecoveryPending: meetingNoteRecoveryTask != nil
        )
    }

    static func sttModelSwitchIsIdle(
        commandRecording: Bool,
        notePhase: MeetingNoteCoordinatorPhase,
        noteStartPending: Bool,
        noteRecoveryPending: Bool
    ) -> Bool {
        !commandRecording && !notePhase.ownsForeground && !noteStartPending && !noteRecoveryPending
    }

    /// An idle cached note coordinator captured the old model; drop it so the
    /// next note uses the new selection. An active note or recovery keeps its own.
    static func shouldInvalidateMeetingNoteCoordinator(
        oldModel: String,
        newModel: String,
        notePhase: MeetingNoteCoordinatorPhase,
        noteStartPending: Bool,
        noteRecoveryPending: Bool
    ) -> Bool {
        oldModel != newModel
            && !notePhase.ownsForeground && !noteStartPending && !noteRecoveryPending
    }

    @discardableResult
    private func persistConfig(_ newConfig: AppConfig, forceWorkspaceDiscovery: Bool = false) -> Error? {
        var newConfig = newConfig
        if let onDisk = configManager.loadAgents() {
            newConfig.agents = Self.agentsToSave(newConfig.agents, previous: config.agents, onDisk: onDisk)
        }
        let oldConfig = config
        config = newConfig

        var saveError: Error?
        do {
            try configManager.save(newConfig)
        } catch {
            NSLog("[RelayRunner] Failed to save config: \(error)")
            saveError = error
        }

        refreshConfiguredWorkspaceDiscoveryIfNeeded(
            oldConfig: oldConfig,
            newConfig: newConfig,
            force: forceWorkspaceDiscovery
        )
        if Self.shouldInvalidateMeetingNoteCoordinator(
            oldModel: oldConfig.stt.model,
            newModel: newConfig.stt.model,
            notePhase: meetingNoteSnapshot.phase,
            noteStartPending: meetingNoteStartTask != nil,
            noteRecoveryPending: meetingNoteRecoveryTask != nil
        ) {
            meetingNoteCoordinator = nil
            meetingNoteCoordinatorNotificationID = nil
        }

        // Hot-reload running services
        guard isRunning else { return saveError }

        // Always tell bridge to reload TTS settings
        SocketClient.bridgeSend("reload")

        // Update overlay config
        if oldConfig.awareness != newConfig.awareness {
            overlayController?.updateConfig(newConfig.awareness)
        }
        overlayController?.holdsToTalk = newConfig.stt.holdsToTalk

        // Restart STT if settings changed, after any in-flight command capture.
        if Self.sttSettingsRequireRestart(old: oldConfig.stt, new: newConfig.stt) {
            restartSTTAfterCurrentRecording()
        }
        return saveError
    }

    /// Any STT change, including the TrueWhisper toggle, rebuilds the engine.
    static func sttSettingsRequireRestart(old: SttConfig, new: SttConfig) -> Bool {
        old != new
    }

    private func restartSTTAfterCurrentRecording() {
        pendingSTTRestartTask?.cancel()
        pendingSTTRestartTask = Task { @MainActor [weak self] in
            while self?.sttEngine?.isRecording == true {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled else { return }
            self.pendingSTTRestartTask = nil
            self.sttEngine?.stop()
            self.startConfiguredSTT(reason: "settings-change", failureLogPrefix: "STT engine restart failed")
        }
    }

    private func refreshConfiguredWorkspaceDiscoveryIfNeeded(
        oldConfig: AppConfig?,
        newConfig: AppConfig,
        force: Bool
    ) {
        guard shouldRefreshWorkspaceDiscovery(
            oldGeneral: oldConfig?.general,
            newGeneral: newConfig.general,
            force: force
        ) else {
            return
        }

        let url = WorkspaceFolder.url(from: newConfig.general.working_directory)
        let general = newConfig.general
        workspaceDiscoveryTask?.cancel()
        workspaceDiscoveryTask = Task { @MainActor [weak self] in
            let errorMessage = await Task.detached(priority: .utility) {
                do {
                    _ = try WorkspaceFolder.refreshDiscovery(for: general)
                    return nil as String?
                } catch {
                    return "\(error)"
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.workspaceDiscoveryTask = nil
            if let errorMessage {
                NSLog(
                    "[RelayRunner] Workspace folder discovery skipped for \(url.path): \(errorMessage)"
                )
                return
            }
            self.refreshWorkspaceActivity(invalidateRoute: true)
        }
    }

    private func shouldRefreshWorkspaceDiscovery(
        oldGeneral: GeneralConfig?,
        newGeneral: GeneralConfig,
        force: Bool
    ) -> Bool {
        guard projectRegistryV2 == nil else { return false }
        if force { return true }

        let hasExplicitWorkspace = !newGeneral.working_directory
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        guard let oldGeneral else {
            return hasExplicitWorkspace
        }
        if oldGeneral.working_directory != newGeneral.working_directory {
            return true
        }
        return hasExplicitWorkspace && oldGeneral.provider != newGeneral.provider
    }

    /// RR-622: preparing general-tasks runs Git, so it runs off the main thread.
    @MainActor
    @discardableResult
    func selectGeneralContext(startsSession: Bool = true, showsTerminal: Bool = true) async -> Bool {
        do {
            guard let registry = projectRegistryV2 else { return false }
            let project = try await Self.performProjectRegistrationWork {
                try registry.ensureGeneralTasksProject()
            }.get()
            return await selectProjectContext(repositoryPath: project.lastResolvedPath, startsSession: startsSession,
                                              showsTerminal: showsTerminal)
        } catch {
            contextSwitchMessage = "general could not be opened: \(error.localizedDescription)"
            return false
        }
    }

    /// `startsSession: false` only browses: the board shows that context and
    /// the session, voice and terminal stay where they are (RR-445).
    /// RR-622: issuing the scope token runs Git, so it runs off the main thread.
    @MainActor
    @discardableResult
    func selectProjectContext(repositoryPath: String, startsSession: Bool = true, showsTerminal: Bool = true) async -> Bool {
        do {
            let context: AssistantSessionContext
            if let registry = projectRegistryV2 {
                let token = try await Self.performProjectRegistrationWork { () -> ConfirmedProjectScopeToken in
                    let token = try registry.scopeToken(matching: repositoryPath)
                    guard registry.validateScopeToken(token).isValid else {
                        throw ProjectRegistryV2Service.ServiceError.staleScope(token.projectID)
                    }
                    return token
                }.get()
                context = .project(token)
            } else {
                let path = WorkspaceFolder.url(from: repositoryPath).resolvingSymlinksInPath().path
                context = AssistantSessionContext(kind: .project, projectID: path, repositoryPath: path)
            }
            guard startsSession else {
                boardContext = context == activeContext ? nil : context
                return true
            }
            return requestContextSelection(context, showsTerminal: showsTerminal)
        } catch {
            contextSwitchMessage = "This project's history is retained. Resolve its location before running work: \(error.localizedDescription)"
            surfaceProjectScopeFailure(String(describing: error))
            return false
        }
    }

    private var canReplaceContextProvider: Bool {
        let delivery = processManager.pendingVoiceCommandDeliveryState()
        let approval: Bool
        if case .actionGlow(let pending) = stateMachine.state { approval = pending != nil }
        else { approval = false }
        return AssistantSessionStore.canReplace(
            recording: sttEngine?.isRecording == true,
            noteCapture: meetingNoteSnapshot.phase.ownsForeground,
            foregroundTurn: ProcessManager.foregroundProviderTurnActive(),
            pendingCommand: delivery == .waiting || delivery == .claimed || delivery == .timedOut
                || embeddedTerminal.hasUnsubmittedInput || stateMachine.state == .speaking || stateMachine.state == .preparing,
            approval: approval || embeddedTerminal.deliveryBlocked || embeddedTerminal.inboxRecoveryBlocker != nil,
            launching: pendingSessionLaunchID != nil
        )
    }

    func clearContextContinuation() {
        do {
            let pendingID = assistantSessionStore.pendingContinuation?.id
            locallyCancelledContinuationID = pendingID
            if let pending = assistantSessionStore.pendingContinuation {
                sessionRegistry.sessions[pending.destination.id]?.cancelContextContinuation(id: pending.id)
            }
            try assistantSessionStore.cancelContinuation()
            pendingContextSelection = nil
            contextSwitchMessage = nil
        } catch { contextSwitchMessage = "Continuation could not be cleared: \(error.localizedDescription)" }
    }

    private func requestContextSelection(_ context: AssistantSessionContext, continuationID: String? = nil,
                                         showsTerminal: Bool = true) -> Bool {
        if continuationID == nil {
            do {
                let pending = assistantSessionStore.pendingContinuation
                if let pending, pending.destination != context {
                    locallyCancelledContinuationID = pending.id
                    sessionRegistry.sessions[pending.destination.id]?.cancelContextContinuation(id: pending.id)
                }
                try assistantSessionStore.cancelContinuation(unless: context)
            }
            catch { contextSwitchMessage = "Continuation could not be saved: \(error.localizedDescription)"; return false }
        }
        // RR-394: another context's session starts beside this one, so only a
        // forwarded continuation or a busy note capture waits.
        if continuationID != nil || (!canReplaceContextProvider && meetingNoteSnapshot.phase.ownsForeground) {
            pendingContextSelection = context
            pendingContextSelectionShowsTerminal = showsTerminal
            contextSwitchMessage = "Switching to \(context.displayName) after the current recording, command or approval finishes."
            return true
        }
        pendingContextSelection = nil
        return newSession(workingDirectory: context.repositoryPath, showsWorkspaceOnLaunch: showsTerminal,
                          agent: SessionAgent(context: context))
    }

    private func reserveContextContinuation(_ request: [String: String], destination: AssistantSessionContext) throws -> String {
        try assistantSessionStore.reconcile(context: activeContext, activeRunIDs: assistantRunIDs(for: activeContext), pendingIntentIDs: assistantPendingIntentIDs())
        guard destination != activeContext, let text = request["text"],
              request["source_context_id"] == activeContext.id,
              let binding = assistantSessionStore.binding(for: activeContext),
              binding.transportSessionID == request["provider_session_id"],
              binding.nativeSessionID == request["native_session_id"] else {
            throw NSError(domain: "RelayContinuation", code: 6, userInfo: [NSLocalizedDescriptionKey: "Continuation requires a different confirmed destination and the current native request."])
        }
        let reply = try ProcessManager.contextContinuationAuthority(operation: "capture", source: request)
        guard reply["status"] as? String == "active", var source = reply["source"] as? [String: String] else {
            throw NSError(domain: "RelayContinuation", code: 7, userInfo: [NSLocalizedDescriptionKey: reply["message"] as? String ?? "The source request is not active."])
        }
        source["source_context_id"] = activeContext.id
        let pending = try assistantSessionStore.reserveContinuation(source: source, destination: destination, text: text)
        guard pending.state == .queued else {
            throw NSError(domain: "RelayContinuation", code: 8, userInfo: [NSLocalizedDescriptionKey: "This continuation was already submitted or needs review; it will not be replayed."])
        }
        continuationSourceReady = false
        return pending.id
    }

    private func reconcileContextContinuation(now: Date = Date()) {
        guard let continuation = assistantSessionStore.pendingContinuation else { return }
        if locallyCancelledContinuationID == continuation.id {
            contextSwitchMessage = "Continuation cancelled locally. Clear it to save that decision; it will not be submitted."
            return
        }
        if continuation.state == .recoveryRequired {
            contextSwitchMessage = continuation.message
            return
        }
        do {
            let operation = continuation.state == .submitting ? "ack" : "check"
            let reply = try ProcessManager.contextContinuationAuthority(operation: operation, source: continuation.source,
                submissionID: continuation.id, destination: continuation.destinationOwner)
            let status = reply["status"] as? String
            if status == "blocked" {
                try assistantSessionStore.updateContinuation(continuation.id, state: .recoveryRequired,
                    message: reply["message"] as? String ?? "Continuation was blocked. Clear it and issue a new request.")
                pendingContextSelection = nil
                contextSwitchMessage = assistantSessionStore.pendingContinuation?.message
                return
            }
            if continuation.state == .submitting {
                if status == "consumed" {
                    try assistantSessionStore.updateContinuation(continuation.id, state: .consumed)
                    contextSwitchMessage = nil
                } else if now.timeIntervalSince(continuation.submittedAt ?? .distantPast) > RelayVoiceCommandDelivery.manualSubmitHookTimeout {
                    try assistantSessionStore.updateContinuation(continuation.id, state: .recoveryRequired,
                        message: "Continuation delivery is uncertain. Clear it and issue a new request after checking the conversation; it will not be resent.")
                    contextSwitchMessage = assistantSessionStore.pendingContinuation?.message
                }
                return
            }
            continuationSourceReady = status == "ready"
            guard continuationSourceReady else { return }
            // RR-397: deliver to the destination's own session, existing or
            // newly started, whether or not it is focused.
            let destination = continuation.destination
            guard let session = sessionRegistry.sessions[destination.id],
                  session.phase == .running, !session.hasUnsubmittedInput, canReplaceContextProvider,
                  let binding = assistantSessionStore.binding(for: destination), let native = binding.nativeSessionID,
                  var owner = continuationDestinationOwners[destination.id],
                  owner["provider_session_id"] == binding.transportSessionID,
                  binding.context == continuation.destination else { return }
            if let registry = projectRegistryV2, let path = continuation.destination.repositoryPath {
                let token = try registry.scopeToken(matching: path)
                guard registry.validateScopeToken(token).isValid, AssistantSessionContext.project(token) == continuation.destination else {
                    throw ProjectRegistryV2Service.ServiceError.staleScope(continuation.destination.projectID ?? path)
                }
            }
            owner["native_session_id"] = native
            // Durable submitting wins before the first PTY byte. No timer,
            // restart or duplicate activation may replay an uncertain paste.
            guard let deliverable = try assistantSessionStore.prepareContinuationDelivery(sourceStatus: status, context: destination,
                ready: session.phase == .running, clearToSend: canReplaceContextProvider, owner: owner, now: now) else { return }
            guard session.submitContextContinuation(deliverable) else {
                try assistantSessionStore.updateContinuation(continuation.id, state: .recoveryRequired,
                    message: "Continuation was not submitted. Clear it and issue a new request; no automatic retry will occur.")
                contextSwitchMessage = assistantSessionStore.pendingContinuation?.message
                return
            }
            contextSwitchMessage = "Forwarding the explicit request to \(destination.displayName); waiting for its native acknowledgement."
        } catch {
            contextSwitchMessage = "Continuation needs review: \(error.localizedDescription). It will not be replayed automatically."
        }
    }

    private func publishConversationState() {
        activeContext = assistantSessionStore.activeContext
        conversationHistory = assistantSessionStore.document.history.sorted { $0.createdAt < $1.createdAt }
        // The Workspace terminal always shows the active context's session.
        sessionRegistry.focus(contextID: activeContext.id)
        syncVoiceFocus()
    }

    private func assistantRunIDs(for context: AssistantSessionContext) -> [Int] {
        Self.assistantRunIDs(for: context, runs: notchActivityRunStates)
    }

    static func assistantRunIDs(for context: AssistantSessionContext, runs: [RunState]) -> [Int] {
        guard let repository = context.repositoryPath else { return [] }
        return runs.filter {
            AssistantSessionStore.samePath($0.repoPath, repository)
                && !["Merged", "Failed", "Canceled", "SpikeCompleted"].contains($0.state)
        }.map(\.runId)
    }

    private func assistantPendingIntentIDs() -> [String] {
        let pending = processManager.pendingVoiceCommandDeliveryState()
        guard pending == .claimed || pending == .waiting || pending == .timedOut else { return [] }
        return [ProcessManager.currentRelayClaimIdentity()?["intent_id"] as? String].compactMap { $0 }
    }

    private func saveAssistantSession(lifecycle: AssistantSessionStore.Lifecycle, context: AssistantSessionContext? = nil) {
        let context = context ?? activeContext
        do {
            try assistantSessionStore.reconcile(context: context, activeRunIDs: assistantRunIDs(for: context),
                                                pendingIntentIDs: assistantPendingIntentIDs())
            try assistantSessionStore.importPublicHistory(context: context)
            try assistantSessionStore.mark(lifecycle, context: context)
            publishConversationState()
        } catch {
            contextSwitchMessage = "Conversation could not be saved: \(error.localizedDescription)"
        }
    }

    /// RR-473: last activity must not depend on a readable provider transcript.
    /// PTY input, a claimed voice turn, or an active provider turn is activity.
    private func observeAssistantActivity(now: Date) throws {
        var observed = embeddedTerminal.lastUserInputAt
        if ProcessManager.foregroundProviderTurnActive() || !assistantPendingIntentIDs().isEmpty
            || embeddedTerminal.hasUnsubmittedInput {
            observed = now
        }
        if let observed { try assistantSessionStore.recordActivity(context: activeContext, at: min(observed, now)) }
        if embeddedTerminal.phase == .running {
            embeddedTerminal.observeTranscript(
                expectedPath: assistantSessionStore.binding(for: activeContext)?.transcriptPath,
                activityObserved: observed != nil)
        }
    }

    /// Reconcile links only; canonical daemon intent/run state is the recovery
    /// authority. A saved history entry is never submitted as another action.
    private func reconcileAssistantContext(now: Date = Date()) {
        guard now.timeIntervalSince(lastContextReconciliation) >= 3 else { return }
        lastContextReconciliation = now
        do {
            try assistantSessionStore.reconcile(context: activeContext, activeRunIDs: assistantRunIDs(for: activeContext),
                                                pendingIntentIDs: assistantPendingIntentIDs())
            try assistantSessionStore.importPublicHistory(context: activeContext)
            try observeAssistantActivity(now: now)
            publishConversationState()
            reconcileContextContinuation(now: now)
            if let selection = pendingContextSelection, canReplaceContextProvider,
               assistantSessionStore.pendingContinuation == nil || continuationSourceReady {
                pendingContextSelection = nil
                _ = newSession(workingDirectory: selection.repositoryPath,
                               showsWorkspaceOnLaunch: pendingContextSelectionShowsTerminal,
                               agent: SessionAgent(context: selection))
                return
            }
        } catch {
            contextSwitchMessage = "Conversation could not be saved. The active session was retained: \(error.localizedDescription)"
        }
    }

    @discardableResult
    func newSession(
        workingDirectory: String? = nil,
        destination: SessionLaunchDestination = .embedded,
        allowDuringFirstRun: Bool = false,
        showsWorkspaceOnLaunch: Bool = true,
        suppressesStartupGreeting: Bool = false,
        recoveryGeneration: String? = nil,
        preservesVoiceBridge: Bool = false,
        setupRechecked: Bool = false,
        bypassesNoteTransition: Bool = false,
        agent: SessionAgent
    ) -> Bool {
        // RR-565: a session starts only once every required setup item is
        // ready; otherwise setup opens at the first unfinished one and the
        // bridge never starts. A recovery relaunch of a running session is
        // not a new start.
        if !preservesVoiceBridge, recoveryGeneration == nil {
            switch SetupGate.sessionStart(setupReadiness.snapshot, rechecked: setupRechecked) {
            case .start:
                break
            case .recheck:
                refreshSetupReadiness { [weak self] _ in
                    _ = self?.newSession(
                        workingDirectory: workingDirectory,
                        destination: destination,
                        allowDuringFirstRun: allowDuringFirstRun,
                        showsWorkspaceOnLaunch: showsWorkspaceOnLaunch,
                        suppressesStartupGreeting: suppressesStartupGreeting,
                        setupRechecked: true,
                        bypassesNoteTransition: bypassesNoteTransition,
                        agent: agent
                    )
                }
                return true
            case .openSetup(let item, let step):
                NSLog("[AppState] Start Session opens setup at item=\(item.rawValue)")
                contextSwitchMessage = Self.finishSetupSessionMessage
                openSetup(at: step)
                return false
            }
        }
        if !bypassesNoteTransition, meetingNoteSnapshot.phase.ownsForeground {
            return transitionFromNoteToSession(
                workingDirectory: workingDirectory,
                destination: destination,
                allowDuringFirstRun: allowDuringFirstRun,
                showsWorkspaceOnLaunch: showsWorkspaceOnLaunch,
                suppressesStartupGreeting: suppressesStartupGreeting,
                recoveryGeneration: recoveryGeneration,
                preservesVoiceBridge: preservesVoiceBridge,
                agent: agent
            )
        }
        if !preservesVoiceBridge {
            pendingContinuityProviderReady = nil
        }
        guard allowsAppShellAccess || allowDuringFirstRun else { return false }
        if preservesVoiceBridge {
            guard destination == .embedded,
                  recoveryGeneration != nil,
                  !processManager.bridgeStopRequested()
            else { return false }
        }
        guard permissions.microphone == .granted else {
            onboarding.showAlways()
            return false
        }
        let projectScopeToken: ConfirmedProjectScopeToken?
        let context: AssistantSessionContext
        let contextWorkingDirectory: String
        let requestedProject = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        do {
            let preparedContext = try Self.prepareSessionContext(workingDirectory: workingDirectory, registry: projectRegistryV2)
            projectScopeToken = preparedContext.projectScopeToken
            // RR-519: each agent is the same project in its own context.
            // RR-523: every start names its agent.
            context = preparedContext.context.inTab(agent.tab)
            contextWorkingDirectory = preparedContext.workingDirectory
        } catch {
            if requestedProject.isEmpty || AssistantSessionStore.samePath(requestedProject, AssistantSessionStore.filesDirectory.path) {
                contextSwitchMessage = "general could not be opened: \(error.localizedDescription)"
                statusText = "general unavailable"
            } else {
                surfaceProjectScopeFailure(String(describing: error))
            }
            return false
        }
        // RR-394: a context with a live session is focused, never replaced or
        // duplicated; other contexts' sessions keep running.
        if !preservesVoiceBridge, sessionRegistry.isLive(context.id) {
            return focusLiveContext(context, showsTerminal: showsWorkspaceOnLaunch)
        }
        guard pendingSessionLaunchID == nil else { return false }
        // RR-519: four agent tabs in all, live or off, however the agent is started.
        if !pmTabIDs.contains(context.id), pmTabIDs.count >= EmbeddedSessionRegistry.maxConcurrentSessions {
            refusePMTab()
            return false
        }
        let previousContext = activeContext
        let session: EmbeddedTerminalSession
        switch sessionRegistry.admit(contextID: context.id) {
        case .start(let admitted):
            session = admitted
        case .focusedExisting:
            // Recovery relaunches only an exited provider.
            return false
        case .refused:
            refusePMTab()
            return false
        }
        if !pmTabIDs.contains(context.id) { pmTabIDs.append(context.id) }
        var previousProcesses: [AssistantManagedProviderProcess] = []
        do {
            try assistantSessionStore.reconcile(context: previousContext, activeRunIDs: assistantRunIDs(for: previousContext),
                                                pendingIntentIDs: assistantPendingIntentIDs())
            try assistantSessionStore.importPublicHistory(context: previousContext)
            // A crash can leave the source process alive after the destination
            // selection was saved. Reconcile every app-owned foreground binding;
            // detached daemon workers have separate ownership and are excluded.
            for binding in assistantSessionStore.document.bindings.values {
                try assistantSessionStore.reconcile(context: binding.context, activeRunIDs: binding.activeRunIDs,
                                                    pendingIntentIDs: binding.pendingIntentIDs)
            }
            // Only leftovers of contexts without a live session are stopped.
            previousProcesses = assistantSessionStore.document.bindings.values
                .filter { !sessionRegistry.isLive($0.context.id) }
                .compactMap(\.managedProcess)
            // A crash survivor mid-turn is never killed to make room.
            if !preservesVoiceBridge, AssistantSessionStore.shouldDeferReplacement(
                hasEmbeddedProvider: false,
                managedProcessStates: previousProcesses.map { $0.state() },
                canReplace: canReplaceContextProvider
            ) {
                sessionRegistry.focus(contextID: previousContext.id)
                pendingContextSelection = context
                pendingContextSelectionShowsTerminal = showsWorkspaceOnLaunch
                contextSwitchMessage = "Switching to \(context.displayName) after the current command or approval finishes."
                return true
            }
            try assistantSessionStore.select(context, provider: config.general.provider.rawValue,
                                             model: config.general.model, savingPreviousContext: true)
            publishConversationState()
        } catch {
            sessionRegistry.focus(contextID: previousContext.id)
            contextSwitchMessage = "Could not save the conversation. The existing context was retained: \(error.localizedDescription)"
            return false
        }
        let request = Self.sessionLaunchRequest(
            from: config,
            workingDirectory: contextWorkingDirectory,
            destination: destination
        )
        let launchConfig = request.config
        // A confirmed-dead provider can be replaced without interrupting the
        // detached bridge that still owns the active voice session. Otherwise
        // the shared bridge is torn down only when no other session uses it.
        if !preservesVoiceBridge {
            processManager.clearBridgeStopRequested()
            if !sessionRegistry.hasLiveSessions { processManager.killBridge() }
        }
        menuSessionActive = true
        sessionStartTime = Date()
        sessionBridgeSeen = false
        activeSessionSuppressesStartupGreeting = suppressesStartupGreeting
        sessionPromptGate.reset()
        activeSessionLaunchConfig = launchConfig
        activeSessionProjectScopeToken = projectScopeToken
        if let projectScopeToken {
            projectScopeCoordinator.confirm(projectScopeToken)
        } else if context.isGeneral {
            projectScopeCoordinator.cancel()
        }
        contextSwitchMessage = nil
        // Bridge is about to launch — assume alive until watchdog says otherwise
        bridgeAliveCache = true
        programBoardWarmUpPending = true
        refreshWorkspaceActivity(invalidateRoute: true)
        // RR-508: the daemon's leftover cleanup runs beside the launch, never before it.
        Self.startLeftoverCleanup { [weak self] stopped in self?.showLeftoverNotice(stopped: stopped) }

        // Start STT if not already running
        if sttEngine == nil {
            startConfiguredSTT(reason: "session-start", failureLogPrefix: "STT engine session start failed")
        }

        let sessionDirectory = WorkspaceFolder.url(from: launchConfig.general.working_directory).path
        let launchID = UUID()
        pendingSessionLaunchID = launchID
        Task { @MainActor in
            guard pendingSessionLaunchID == launchID else { return }
            defer {
                if pendingSessionLaunchID == launchID {
                    pendingSessionLaunchID = nil
                }
            }
            do {
                for process in previousProcesses {
                    guard process.requestTermination() else {
                        throw EmbeddedTerminalProcessError.alreadyRunning
                    }
                }
                let teardownDeadline = Date().addingTimeInterval(5)
                func previousProcessStillLives() -> Bool {
                    previousProcesses.contains { [.matching, .unknown].contains($0.state()) }
                }
                while session.hasLiveEmbeddedProcess || previousProcessStillLives(), Date() < teardownDeadline {
                    try await Task.sleep(nanoseconds: 50_000_000)
                    guard pendingSessionLaunchID == launchID else { return }
                }
                guard !session.hasLiveEmbeddedProcess, !previousProcessStillLives() else {
                    contextSwitchMessage = "The previous provider is still running. No replacement was launched; close that session and try again."
                    throw EmbeddedTerminalProcessError.alreadyRunning
                }
                try session.beginPreparing(
                    providerName: launchConfig.general.provider.displayName,
                    providerKey: launchConfig.general.provider.rawValue,
                    workingDirectory: sessionDirectory,
                    recordDiagnostics: request.destination == .embedded
                )
                let voiceDelivery: ProcessManager.SessionVoiceDelivery =
                    (request.destination == .embedded) ? .appOwned : .agentSkill
                let updatedAgentBinary = try await Task.detached(priority: .userInitiated) {
                    try ProcessManager.updateHarness(config: launchConfig)
                }.value
                guard pendingSessionLaunchID == launchID,
                      session.phase == .preparing else { return }
                // RR-398: one shared bridge serves every session; a second
                // session joins it instead of restarting it.
                let joinsVoiceBridge = !preservesVoiceBridge
                    && sessionRegistry.liveContextIDs.contains { $0 != context.id }
                    && processManager.bridgeAlive()
                // With the greeting turned off in Settings the bridge holds it
                // and is never asked for it; the first messenger reply stays.
                let greets = launchConfig.tts.startup_greeting
                let greetingRoute = Self.startupGreetingRoute(
                    suppressesStartupGreeting: suppressesStartupGreeting || !greets,
                    startsVoiceBridge: !preservesVoiceBridge,
                    joinsVoiceBridge: joinsVoiceBridge,
                    phoneInRemoteMode: request.destination == .embedded
                        && sessionControlServer?.phoneInRemoteMode == true
                )
                let greetingWaitsForProvider = StartupGreetingGate.waitsForProvider(
                    route: greetingRoute,
                    startsVoiceBridge: !preservesVoiceBridge,
                    embedded: request.destination == .embedded
                )
                let nativeResumeID = assistantSessionStore.launchResumeID(
                    for: context, provider: launchConfig.general.provider.rawValue, model: launchConfig.general.model)
                let prepared = try processManager.prepareNewSession(
                    config: launchConfig,
                    voiceDelivery: voiceDelivery,
                    suppressStartupGreeting: suppressesStartupGreeting,
                    holdStartupGreeting: greetingRoute == .afterRemoteDevice || greetingWaitsForProvider || !greets,
                    sessionEventPath: session.diagnosticEventPath,
                    projectScopeToken: projectScopeToken,
                    recoveryGeneration: recoveryGeneration,
                    startsVoiceBridge: !preservesVoiceBridge,
                    joinsRunningVoiceBridge: joinsVoiceBridge,
                    updatedAgentBinary: updatedAgentBinary,
                    sessionContext: context,
                    conversationID: conversationID,
                    transportSessionID: launchID.uuidString.lowercased(),
                    nativeResumeID: nativeResumeID,
                    providerBindingPath: assistantSessionStore.bindingURL(transportSessionID: launchID.uuidString.lowercased()).path,
                    publicHandoff: assistantSessionStore.publicHandoff(for: context),
                    preservesContextAuthorization: assistantSessionStore.pendingContinuation.map { $0.state == .queued && $0.destination == context } == true
                )
                try assistantSessionStore.begin(context: context, provider: launchConfig.general.provider.rawValue,
                                               model: launchConfig.general.model, transportSessionID: launchID.uuidString.lowercased())
                agentSessionStarts[SessionAgent(context: context)] = Date()
                if nativeResumeID != nil { resumingContextIDs.insert(context.id) } else { resumingContextIDs.remove(context.id) }
                continuationDestinationOwners[context.id] = ["provider": prepared.target.providerMetadataValue,
                    "provider_session_id": prepared.providerSessionID ?? "", "app_session_id": prepared.appSessionID ?? "",
                    "recovery_generation": prepared.recoveryGeneration ?? "", "foreground_gate_handle": prepared.foregroundGateHandle ?? ""]
                if preservesVoiceBridge {
                    guard let context = pendingContinuityProviderReady,
                          let authorized = context.authorizingReplacement(
                            providerSessionID: prepared.providerSessionID,
                            appSessionID: prepared.appSessionID,
                            foregroundGateHandle: prepared.foregroundGateHandle,
                            provider: prepared.target.providerMetadataValue
                          ) else {
                        throw ProcessManager.SessionLaunchPreparationError.invalidRecoveryLaunch
                    }
                    pendingContinuityProviderReady = authorized
                }
                if let generation = prepared.recoveryGeneration {
                    let sessionID = ContinuityRecoveryRequest.projectSessionIdentifier(
                        repositoryPath: prepared.workingDirectory
                    )
                    continuityRecoveryGenerationBySession[sessionID] = generation
                }
                sessionStartTime = Date()
                switch request.destination {
                case .embedded:
                    sessionRegistry.setSpool(prepared.spool, for: context.id)
                    try session.start(prepared)
                case .externalTerminal:
                    guard processManager.launchPreparedSessionInTerminal(prepared) else {
                        throw ProcessManager.SessionLaunchPreparationError.externalTerminalLaunch
                    }
                    session.markExternal(
                        providerName: launchConfig.general.provider.displayName,
                        workingDirectory: prepared.workingDirectory
                    )
                }
                voiceContextID = context.id
                syncVoiceFocus(force: joinsVoiceBridge)
                // RR-565: the session-run flag records a launch that started.
                onboarding.markSessionRun()
                // RR-565: the greeting waits for the provider to pass its
                // launch gate, so a launch that stops there never greets. A
                // session that joins the bridge asks for its own greeting, in
                // its agent's voice. RR-563: the phone reattaches to a new
                // bridge only after it starts, so with a phone in Remote mode
                // the greeting also waits for it.
                if greetingWaitsForProvider, let key = sessionRegistry.spool(for: context.id)?.key {
                    startupGreetings.hold(
                        contextID: context.id,
                        key: key,
                        waitsForRemoteDevice: greetingRoute == .afterRemoteDevice
                    )
                } else {
                    startupGreetings.drop(contextID: context.id)
                }
            } catch {
                guard pendingSessionLaunchID == launchID else { return }
                startupGreetings.drop(contextID: context.id)
                saveAssistantSession(lifecycle: .interrupted, context: context)
                pendingContinuityProviderReady = nil
                if !preservesVoiceBridge {
                    continuityRecoveryGenerationBySession.removeValue(
                        forKey: ContinuityRecoveryRequest.projectSessionIdentifier(
                            repositoryPath: launchConfig.general.working_directory
                        )
                    )
                }
                session.markFailed(error)
                if preservesVoiceBridge {
                    bridgeAliveCache = processManager.bridgeAlive()
                    menuSessionActive = bridgeAliveCache
                    statusText = bridgeAliveCache ? "Session reconnecting" : "Ready"
                } else if sessionRegistry.hasLiveSessions {
                    // Other contexts keep their sessions and the shared bridge.
                } else {
                    processManager.killBridge(stopRequested: true)
                    menuSessionActive = false
                    activeSessionLaunchConfig = nil
                    activeSessionProjectScopeToken = nil
                    projectScopeCoordinator.cancel()
                    bridgeAliveCache = false
                    sessionBridgeSeen = false
                    activeSessionSuppressesStartupGreeting = false
                    sessionStartTime = .distantPast
                    statusText = "Ready"
                }
                NSLog("[AppState] Failed to start session: \(error)")
                if showsWorkspaceOnLaunch { programBoardOverlay.showTerminal() }
                return
            }
        }
        isRunning = true
        if menuSessionActive {
            statusText = activeProviderInteractiveReady ? "Session" : "Starting session"
        }

        // Ensure overlay is running
        if overlayController == nil { startOverlay() }
        if !showsWorkspaceOnLaunch {
            return menuSessionActive
        }
        if request.destination == .externalTerminal && menuSessionActive {
            if programBoardOverlay.isVisible {
                programBoardOverlay.hide()
            }
        } else {
            programBoardOverlay.showTerminal()
        }
        return menuSessionActive
    }

    private func transitionFromNoteToSession(
        workingDirectory: String?,
        destination: SessionLaunchDestination,
        allowDuringFirstRun: Bool,
        showsWorkspaceOnLaunch: Bool,
        suppressesStartupGreeting: Bool,
        recoveryGeneration: String?,
        preservesVoiceBridge: Bool,
        agent: SessionAgent
    ) -> Bool {
        guard let coordinator = meetingNoteCoordinator else { return false }
        // The destination path is captured now. Later Workspace selection
        // changes cannot redirect the source note or this requested session.
        let destinationProject = (workingDirectory ?? projectRegistryV2?.generalTasksDirectory.path
            ?? AssistantSessionStore.filesDirectory.path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pendingStartTask = meetingNoteStartTask
        let pendingRecoveryTask = meetingNoteRecoveryTask
        meetingNoteTransitionID &+= 1
        let transitionID = meetingNoteTransitionID
        stopMeetingNoteOptionGesture()
        applyMeetingNoteSnapshot(Self.stoppingMeetingNoteSnapshot(from: meetingNoteSnapshot))
        startMeetingNoteOptionGesture()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let startTask = pendingStartTask {
                    _ = try await startTask.value
                }
                _ = try await Self.finalizeMeetingNoteBeforeWorkSession(
                    pendingRecovery: pendingRecoveryTask,
                    coordinator: coordinator
                ) { saved in
                    guard transitionID == self.meetingNoteTransitionID else { return false }
                    self.applyMeetingNoteSnapshot(saved)
                    self.meetingNoteCoordinator = nil
                    self.meetingNoteCoordinatorNotificationID = nil
                    self.meetingNoteStartTask = nil
                    self.meetingNoteRecoveryTask = nil
                    return self.newSession(
                        workingDirectory: destinationProject,
                        destination: destination,
                        allowDuringFirstRun: allowDuringFirstRun,
                        showsWorkspaceOnLaunch: showsWorkspaceOnLaunch,
                        suppressesStartupGreeting: suppressesStartupGreeting,
                        recoveryGeneration: recoveryGeneration,
                        preservesVoiceBridge: preservesVoiceBridge,
                        bypassesNoteTransition: true,
                        agent: agent
                    )
                }
            } catch {
                guard transitionID == self.meetingNoteTransitionID else { return }
                self.meetingNoteRecoveryTask = nil
                let snapshot = await coordinator.snapshot()
                self.applyMeetingNoteSnapshot(snapshot)
                // A failed local save deliberately leaves STT stopped and does
                // not launch either provider or silently resume capture.
            }
        }
        return true
    }

    @MainActor
    static func finalizeMeetingNoteBeforeWorkSession(
        pendingRecovery: Task<MeetingNoteCoordinatorSnapshot, Error>? = nil,
        coordinator: MeetingNoteCoordinator,
        launch: (MeetingNoteCoordinatorSnapshot) -> Bool
    ) async throws -> Bool {
        if let pendingRecovery {
            _ = try await pendingRecovery.value
        }
        let saved = try await coordinator.stop()
        return launch(saved)
    }

    private func updateWorkspaceActivityPolling() {
        let shouldPoll = notchActivityPollingActive
        if shouldPoll, workspaceActivityTimer == nil {
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.refreshWorkspaceActivity()
            }
            RunLoop.main.add(timer, forMode: .common)
            workspaceActivityTimer = timer
        } else if !shouldPoll {
            workspaceActivityTimer?.invalidate()
            workspaceActivityTimer = nil
            cancelWorkspaceActivityRefresh(invalidate: false)
        }
    }

    private func prepareOnboardingTutorialSpeech() -> Bool {
        guard processManager.startTutorialTTS() else {
            stopOnboardingTutorialSpeech()
            return false
        }
        onboardingTutorialSpeechActive = true
        updateSTTPollTimer()
        // The tutorial waits for speech readiness, so make sure loading began.
        switch Self.tutorialSpeechStart(
            engineExists: sttEngine != nil,
            engineFailed: sttEngineError != nil,
            microphone: permissions.microphone
        ) {
        case .start:
            Self.speechLog("[AppState] Tutorial started speech recognition")
            startAwareness()
        case .restartFailed:
            Self.speechLog("[AppState] Tutorial restarted failed speech recognition")
            retrySTTSetup()
        case .running:
            break
        case .waitForMicrophone:
            Self.speechLog("[AppState] Tutorial speech waits for microphone access")
        }
        sttEngine?.tutorialActive = true
        syncCommandCaptureOwnership()
        stateMachine.dismissSessionPrompt()
        return true
    }

    enum TutorialSpeechStart: Equatable {
        case running
        case start
        case restartFailed
        case waitForMicrophone
    }

    /// What a tutorial step that needs speech must do so Caps Lock works,
    /// including a step resumed straight after a relaunch. The engine owns the
    /// Caps Lock gesture, so starting it also arms the gesture.
    static func tutorialSpeechStart(engineExists: Bool,
                                    engineFailed: Bool,
                                    microphone: PermissionStatus) -> TutorialSpeechStart {
        guard microphone == .granted else { return .waitForMicrophone }
        if !engineExists { return .start }
        return engineFailed ? .restartFailed : .running
    }

    private func surfaceProjectScopeFailure(_ detail: String) {
        statusText = "Select a project"
        if overlayController == nil { startOverlay() }
        stateMachine.showProgramStatus(
            title: "Project selection required",
            body: detail
        )
        syncNotchActivitySurface()
        showWorkspaceWork()
    }

    /// What the tutorial's recording step needs to explain a silent Caps Lock.
    private func onboardingTutorialRecordingProbe() -> OnboardingTutorialRecordingProbe {
        return OnboardingTutorialRecordingProbe(
            speech: setupRuntimeReadiness,
            microphone: permissions.microphone,
            keyboardAccess: PermissionKind.keyMonitoringStatus(permissions.status(for:)),
            microphoneCaptureReady: sttEngine?.isMicrophoneCaptureReady ?? false,
            capsLockOn: activationKeyIsOn(),
            capsLockKeyEvents: sttEngine?.capsLockKeyEventCount ?? 0,
            capsLock: CapsLockKeyboardConfiguration.current(),
            holdsToTalk: config.stt.holdsToTalk
        )
    }

    private func stopOnboardingTutorialSpeech() {
        // The tutorial presentation can remain alive for its Workspace step.
        // Only the explicitly started speech lifecycle owns the microphone.
        onboardingTutorialSpeechActive = false
        sttEngine?.tutorialActive = false
        syncCommandCaptureOwnership()
        processManager.stopTutorialTTS()
    }

    /// RR-569: until a usable Git exists, the general session runs in the
    /// plain files folder instead of the general-tasks repository, so nothing
    /// runs Git before setup has it.
    static func prepareSessionContext(
        workingDirectory: String?,
        registry: ProjectRegistryV2Service?,
        filesDirectory: URL = AssistantSessionStore.filesDirectory,
        gitReady: () -> Bool = { RelayGit.current() != nil }
    ) throws -> (context: AssistantSessionContext, projectScopeToken: ConfirmedProjectScopeToken?, workingDirectory: String) {
        var requestedProject = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if requestedProject.isEmpty || AssistantSessionStore.samePath(requestedProject, filesDirectory.path) {
            if let registry, gitReady() {
                requestedProject = try registry.ensureGeneralTasksProject().lastResolvedPath
            } else {
                try FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                return (.general, nil, filesDirectory.resolvingSymlinksInPath().path)
            }
        }
        if let registry {
            let token = try registry.scopeToken(matching: requestedProject)
            guard registry.validateScopeToken(token).isValid else {
                throw ProjectRegistryV2Service.ServiceError.staleScope(token.projectID)
            }
            let context = AssistantSessionContext.project(token)
            return (context, token, context.workingDirectory)
        }
        let path = WorkspaceFolder.url(from: requestedProject).resolvingSymlinksInPath().path
        return (AssistantSessionContext(kind: .project, projectID: path, repositoryPath: path), nil, path)
    }

    static func sessionLaunchRequest(
        from config: AppConfig,
        workingDirectory: String?,
        destination: SessionLaunchDestination = .embedded
    ) -> SessionLaunchRequest {
        SessionLaunchRequest(
            config: sessionLaunchConfig(from: config, workingDirectory: workingDirectory),
            destination: destination
        )
    }

    static func sessionLaunchConfig(from config: AppConfig, workingDirectory: String?) -> AppConfig {
        var launchConfig = config
        let trimmed = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            launchConfig.general.working_directory = trimmed
        }
        return launchConfig
    }

    func ttsCommand(_ cmd: String) {
        SocketClient.ttsSend(cmd)
    }

    func showProgramStatus() {
        if overlayController == nil { startOverlay() }
        stateMachine.showProgramStatus(title: "Program Status", body: "Loading program status...")
        syncNotchActivitySurface()

        programStatusTask?.cancel()
        programStatusTask = Task { [weak self] in
            do {
                let message = try await OrchestratorClient.fetchProgramStatusOverlay()
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self, title = message.title, body = message.body] in
                    self?.stateMachine.showProgramStatus(title: title, body: body)
                    self?.syncNotchActivitySurface()
                }
            } catch {
                guard !Task.isCancelled else { return }
                let message = ProgramStatusOverlayFormatter.errorMessage(for: error)
                await MainActor.run { [weak self, title = message.title, body = message.body] in
                    self?.stateMachine.showProgramStatus(title: title, body: body)
                    self?.syncNotchActivitySurface()
                }
            }
        }
    }

    func showServiceLifecycleDetail(_ message: String) {
        if overlayController == nil { startOverlay() }
        stateMachine.showProgramStatus(title: "Service Status", body: message)
        syncNotchActivitySurface()
    }

    func toggleRecording() {
        guard permissions.microphone == .granted else {
            permissions.requestMicrophonePrompt { _ in }
            return
        }
        remoteDeviceSession.userTookOver()
        sttEngine?.toggleRecording()
    }

    /// Show or hide the unified Workspace overlay. Single-repo sessions scope
    /// Work to that repo; workspace sessions aggregate discovered child repos.
    @discardableResult
    func toggleBoard(recognizedAt: CFTimeInterval? = nil) -> Bool {
        // RR-566: an open Workspace always closes, whatever setup state
        // arrived while it was open. RR-586: a covered detached window
        // comes forward instead of closing.
        if programBoardOverlay.isVisible {
            return programBoardOverlay.toggle(recognizedAt: recognizedAt)
        }
        guard allowsAppShellAccess else { return false }
        return programBoardOverlay.toggle(recognizedAt: recognizedAt)
    }

    func toggleWorkspace() {
        _ = toggleBoard()
    }

    func toggleSessionWheel() {
        guard allowsAppShellAccess else { return }
        sessionWheel.toggle()
    }

    private func refreshSessionWheel(_ model: SessionWheelModel) {
        model.notePhase = meetingNoteSnapshot.phase
        model.keepAwake = keepAwake.state
        model.remoteMode = remoteModeTarget.map { $0.isOn ? .on : .off } ?? .unavailable
        model.autoPlay = config.tts.auto_play
        // RR-662: a change waits for the capture running now.
        model.voiceInput = SessionWheelVoiceInput(
            voiceInput, recording: sttEngine.flatMap { $0.isRecording ? $0.voiceInput : nil })
        model.canCreateTicket = programBoardOverlay.canCreateTicket
        if pendingSessionLaunchID != nil {
            model.startUnavailableReason = "Agent starting"
        } else if meetingNoteSnapshot.phase.ownsForeground {
            model.startUnavailableReason = "Finish notes first"
        } else {
            model.startUnavailableReason = nil
        }
        // RR-521: the submenu always shows the four agents, running or not.
        let statuses = agentStatuses
        model.runningAgents = Set(statuses.filter(\.isRunning).map(\.agent))
        model.activeAgent = statuses.first(where: \.isActive)?.agent
        model.attentionAgents = Set(sessionRegistry.attentionContextIDs.compactMap { SessionAgent(contextID: $0) })
        model.refresh(sessions: sessionRegistry.hasLiveSessions
            ? [SessionWheelSession(id: Self.wheelSessionID, name: sessionLabel(contextID: activeContext.id),
                                   isFocused: true)]
            : [])
    }

    static let wheelSessionID = "pm-session"

    /// Remote mode always turns Keep Awake on, so the Mac stays reachable while
    /// the user is away from it. Turning Remote mode off leaves Keep Awake as it
    /// is: only the user turns it off.
    func keepAwakeForRemoteMode() {
        switch keepAwake.state {
        case .off, .failed: keepAwake.toggle()
        default: break
        }
    }

    /// RR-645: the phone the wheel's Remote mode tile shows: the active device
    /// when it is connected, else the newest; nil with no phone connected.
    private var remoteModeTarget: RelayRemoteModeTarget? {
        guard let server = sessionControlServer else { return nil }
        return .resolve(phones: server.connectedPhones, activeDeviceID: remoteDeviceSession.activeDeviceID,
                        bridgeMode: remoteDeviceSession.remoteMode(of:))
    }

    /// RR-521: the wheel's only start, switch and stop paths. A start resumes
    /// the agent's conversation and makes it active without opening
    /// Workspace; with no session running it starts the session.
    private func performAgentWheelAction(_ action: SessionWheelAgentAction) -> Bool {
        guard allowsAppShellAccess else { return false }
        switch action {
        case .start(let agent):
            return sessionRegistry.hasLiveSessions
                ? openPMTab(agent: agent, showsTerminal: false)
                : newSession(showsWorkspaceOnLaunch: false, agent: agent)
        case .switchTo(let agent):
            guard let contextID = liveContextID(of: agent) else { return false }
            return switchToSession(contextID)
        case .stop(let agent):
            guard let contextID = liveContextID(of: agent) else { return false }
            stopPMTab(contextID)
            return true
        }
    }

    /// Makes a live session the one you talk to, with the switch notice.
    private func switchToSession(_ contextID: String) -> Bool {
        guard contextID != activeContext.id else { return true }
        let name = sessionLabel(contextID: contextID)
        let recording = sttEngine?.isRecording == true
        guard selectPMTab(contextID, showsTerminal: false) else { return false }
        showSessionSwitchNotice(SessionSwitchNotice(
            switchingTo: name, focused: activeContext.id == contextID,
            pending: pendingContextSelection?.id == contextID || pendingSessionLaunchID != nil,
            recording: recording
        ))
        return true
    }

    /// When another running agent's reply starts playing, that agent becomes
    /// the one you talk to next, so a reply never goes to the wrong agent.
    private func followSpeakingAgent() {
        guard allowsAppShellAccess, config.awareness.follow_speaking_agent,
              let key = stateMachine.speechPresentation?.sessionKey,
              let contextID = sessionRegistry.liveContextIDs.first(where: { sessionRegistry.spool(for: $0)?.key == key }),
              contextID != activeContext.id,
              Self.followsSpeakingAgent(
                  recording: sttEngine?.isRecording == true,
                  lastTranscriptDeliveredAt: lastTranscriptDeliveredAt,
                  now: Date()
              )
        else { return }
        _ = switchToSession(contextID)
    }

    /// Not while you are recording, nor just after you spoke to the current
    /// agent: what you were saying stays with the agent you addressed.
    static func followsSpeakingAgent(recording: Bool, lastTranscriptDeliveredAt: Date?, now: Date) -> Bool {
        guard !recording else { return false }
        guard let sent = lastTranscriptDeliveredAt else { return true }
        return now.timeIntervalSince(sent) >= followSpeakingAgentQuietSeconds
    }

    static let followSpeakingAgentQuietSeconds: TimeInterval = 5

    /// Shift-Option and Shift-Control: switch to the next or previous running
    /// agent in table order, wrapping around, the way the wheel switches.
    private func cycleAgent(_ direction: AgentCycleGesture.Direction) {
        let running = SessionAgent.allCases.filter { liveContextID(of: $0) != nil }
        guard let next = Self.agent(after: SessionAgent(contextID: activeContext.id), in: running,
                                    direction: direction) else { return }
        _ = performAgentWheelAction(.switchTo(next))
    }

    /// The agent one step from `current` among `running`, wrapping around;
    /// nil when there is no other agent to switch to.
    static func agent(after current: SessionAgent?, in running: [SessionAgent],
                      direction: AgentCycleGesture.Direction) -> SessionAgent? {
        let ordered = running.sorted { $0.order < $1.order }
        guard let current, let index = ordered.firstIndex(of: current) else { return ordered.first }
        guard ordered.count > 1 else { return nil }
        let step = direction == .forward ? 1 : ordered.count - 1
        return ordered[(index + step) % ordered.count]
    }

    /// The agent's live session, preferring the active context's project.
    private func liveContextID(of agent: SessionAgent) -> String? {
        let live = sessionRegistry.liveContextIDs.filter { SessionAgent(contextID: $0) == agent }
        return live.first { $0 == activeContext.inTab(agent.tab).id } ?? live.first
    }

    private func performNoteWheelAction(_ action: SessionWheelNoteAction) -> Bool {
        guard allowsAppShellAccess, action.isEnabled(for: meetingNoteSnapshot.phase) else { return false }
        switch action {
        case .recording:
            if !meetingNoteSnapshot.phase.ownsForeground {
                return startNoteTaker(workingDirectory: GlobalNoteStore.repositoryPath)
            }
            guard meetingNoteCoordinator != nil else { return false }
            stopNoteTaker()
        case .cancel:
            guard meetingNoteCoordinator != nil else { return false }
            cancelNoteTaker()
        case .pause:
            guard let coordinator = meetingNoteCoordinator else { return false }
            let paused = meetingNoteSnapshot.phase != .paused
            let transitionID = meetingNoteTransitionID
            Task { @MainActor [weak self] in
                guard let self, transitionID == self.meetingNoteTransitionID else { return }
                await coordinator.setPaused(paused)
                let snapshot = await coordinator.snapshot()
                guard transitionID == self.meetingNoteTransitionID else { return }
                self.applyMeetingNoteSnapshot(snapshot)
            }
        }
        return true
    }

    func showWorkspaceSettings() {
        guard allowsAppShellAccess else {
            onboarding.resumeAgentLoginIfWaiting()
            return
        }
        if overlayController == nil { startOverlay() }
        programBoardOverlay.showSettings()
    }

    private func showWorkspaceWork() {
        guard allowsAppShellAccess else { return }
        if overlayController == nil { startOverlay() }
        programBoardOverlay.showWork()
    }

    var usesProjectRegistryV2: Bool {
        projectRegistryV2 != nil
    }

    func registeredProjectsV2() -> [RegisteredProjectV2] {
        (try? projectRegistryV2?.projects()) ?? []
    }

    /// RR-622: each availability check runs Git, so the checks run off the
    /// main thread and the board is told once, when they are all done.
    @MainActor
    func refreshRegisteredProjects(_ projectIDs: [String]) async {
        guard let projectRegistryV2, !projectIDs.isEmpty else { return }
        _ = await Self.performProjectRegistrationWork {
            for projectID in projectIDs {
                _ = try? projectRegistryV2.refreshAvailability(projectID: projectID)
            }
        }
        invalidateConfirmedProjectScopeIfNeeded()
        refreshWorkspaceActivity(invalidateRoute: true)
    }

    func removeRegisteredProject(_ projectID: String) throws {
        guard let projectRegistryV2 else {
            throw ProjectRegistryV2Service.ServiceError.projectNotFound(projectID)
        }
        try projectRegistryV2.removeProject(projectID: projectID, confirmed: true)
        if activeSessionProjectScopeToken?.projectID == projectID {
            projectScopeCoordinator.cancel(projectID: projectID)
            activeSessionProjectScopeToken = nil
        }
        invalidateConfirmedProjectScopeIfNeeded()
        syncGeneralSessionProjectAccess()
        refreshWorkspaceActivity(invalidateRoute: true)
    }

    func addExistingProject(
        resumeInSettings: Bool = false,
        completion: ((Result<RegisteredProjectV2, Error>) -> Void)? = nil
    ) {
        guard let projectRegistryV2 else { return }
        WorkspaceDirectoryPicker.present(
            hideWorkspace: { [weak self] ready in
                guard let self else {
                    ready()
                    return
                }
                self.suspendWorkspaceForProjectPicker(ready)
            },
            presentPanel: {
                WorkspaceDirectoryPicker.runAppKitDirectoryPanel(
                    message: "Choose an existing project folder"
                )?.path
            },
            restoreWorkspace: { [weak self] path in
                guard let self else { return }
                guard let path else {
                    self.resumeWorkspace(afterProjectManagementInSettings: resumeInSettings)
                    return
                }
                self.performProjectRegistration(
                    resumeInSettings: resumeInSettings,
                    completion: completion
                ) {
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    return try projectRegistryV2.registerExistingProject(at: url)
                }
            }
        )
    }

    func createProject(
        resumeInSettings: Bool = false,
        completion: ((Result<RegisteredProjectV2, Error>) -> Void)? = nil
    ) {
        guard let projectRegistryV2 else { return }
        WorkspaceDirectoryPicker.present(
            hideWorkspace: { [weak self] ready in
                guard let self else {
                    ready()
                    return
                }
                self.suspendWorkspaceForProjectPicker(ready)
            },
            presentPanel: {
                let panel = NSSavePanel()
                panel.title = "Create Project"
                panel.message = "Choose a new folder for the Git repository."
                panel.nameFieldLabel = "Project name:"
                panel.nameFieldStringValue = "New Project"
                panel.canCreateDirectories = true
                return WorkspaceDirectoryPicker.runAppKitPanel(panel)
            }
        ) { [weak self] selectedURL in
            guard let self else { return }
            guard let selectedURL else {
                self.resumeWorkspace(afterProjectManagementInSettings: resumeInSettings)
                return
            }
            self.performProjectRegistration(
                resumeInSettings: resumeInSettings,
                completion: completion
            ) {
                try projectRegistryV2.createProject(at: selectedURL)
            }
        }
    }

    private func performProjectRegistration(
        resumeInSettings: Bool,
        completion: ((Result<RegisteredProjectV2, Error>) -> Void)?,
        operation: @escaping () throws -> RegisteredProjectV2
    ) {
        Task { @MainActor [weak self] in
            let result = await Self.performProjectRegistrationWork(operation)
            guard let self else { return }
            switch result {
            case .success(let project):
                self.syncGeneralSessionProjectAccess()
                self.refreshWorkspaceActivity(invalidateRoute: true) {
                    self.resumeWorkspace(afterProjectManagementInSettings: resumeInSettings)
                    completion?(.success(project))
                }
            case .failure(let error):
                self.surfaceProjectManagementFailure(error)
                self.resumeWorkspace(afterProjectManagementInSettings: resumeInSettings)
                completion?(.failure(error))
            }
        }
    }

    static func performProjectRegistrationWork<T>(
        _ operation: @escaping () throws -> T
    ) async -> Result<T, Error> {
        await Task.detached(priority: .utility) {
            Result { try operation() }
        }.value
    }

    func locateRegisteredProject(
        _ projectID: String,
        resumeInSettings: Bool = true,
        completion: ((Result<RegisteredProjectV2, Error>) -> Void)? = nil
    ) {
        guard let projectRegistryV2 else { return }
        WorkspaceDirectoryPicker.present(
            hideWorkspace: { [weak self] ready in
                guard let self else {
                    ready()
                    return
                }
                self.suspendWorkspaceForProjectPicker(ready)
            },
            presentPanel: {
                WorkspaceDirectoryPicker.runAppKitDirectoryPanel(
                    message: "Locate the registered Git repository"
                )?.path
            },
            restoreWorkspace: { [weak self] path in
                guard let self else { return }
                defer { self.resumeWorkspace(afterProjectManagementInSettings: resumeInSettings) }
                guard let path else { return }
                do {
                    let project = try projectRegistryV2.locate(
                        projectID: projectID,
                        selectedURL: URL(fileURLWithPath: path, isDirectory: true)
                    )
                    self.invalidateConfirmedProjectScopeIfNeeded()
                    self.syncGeneralSessionProjectAccess()
                    self.refreshWorkspaceActivity(invalidateRoute: true)
                    completion?(.success(project))
                } catch {
                    self.surfaceProjectManagementFailure(error)
                    completion?(.failure(error))
                }
            }
        )
    }

    private func resumeWorkspace(afterProjectManagementInSettings settings: Bool) {
        if settings {
            programBoardOverlay.showSettings()
        } else {
            programBoardOverlay.showWork()
        }
    }

    private func invalidateConfirmedProjectScopeIfNeeded() {
        guard let projectRegistryV2 else { return }
        projectScopeCoordinator.invalidateIfNeeded(using: projectRegistryV2.validateScopeToken)
        activeSessionProjectScopeToken = projectScopeCoordinator.inheritedToken()
    }

    /// RR-442: keep a running general Claude session's directory grants in
    /// line with the registry; Claude reloads them without a restart.
    private func syncGeneralSessionProjectAccess() {
        guard let projectRegistryV2 else { return }
        do {
            try GeneralSessionAccess.syncClaudeSettings(registry: projectRegistryV2)
        } catch {
            NSLog("[AppState] General Claude directory settings not updated: \(error)")
        }
    }

    /// RR-442: a token for one registered project, issued only to the general
    /// session (`contextID` comes from the caller's launch environment).
    @MainActor
    func issueGeneralSessionScopeToken(project reference: String, contextID: String?) async -> ProjectScopeTokenReply {
        guard let registry = projectRegistryV2 else {
            return .failed(message: "The Relay Runner project registry is unavailable.")
        }
        return await Task.detached(priority: .utility) {
            do {
                let token = try GeneralSessionAccess.issueToken(
                    for: reference, requestingContextID: contextID, registry: registry
                )
                let displayName = (try? registry.project(projectID: token.projectID).displayName) ?? token.projectID
                try? GeneralSessionAccess.syncClaudeSettings(registry: registry)
                return ProjectScopeTokenReply.issued(token, displayName: displayName)
            } catch {
                return .failed(message: String(describing: error))
            }
        }.value
    }

    /// RR-443: canonical turn ids in which `find_project` found no confident
    /// match. `register_project` refuses in those turns: the user's answer to
    /// "existing or new?" arrives in a later turn.
    @ObservationIgnored private var unresolvedProjectLookupTurns: [String] = []
    @ObservationIgnored private var voiceProjectRegistrationInFlight = false

    /// RR-443: read-only match of a spoken name against the project registry.
    @MainActor
    func findProjectByName(_ name: String, source: [String: String]?) async -> ProjectLookupReply {
        guard let registry = projectRegistryV2 else {
            return .failed(message: "The Relay Runner project registry is unavailable.")
        }
        let lookup = await Task.detached(priority: .utility) { () -> Result<(ProjectNameMatcher.Result, String?), Error> in
            Result {
                let result = ProjectNameMatcher.match(name, in: try registry.projects().map(ProjectNameMatcher.Candidate.init))
                guard result.status != .exact, result.status != .folder, let source else { return (result, nil) }
                return (result, Self.activeCanonicalTurnID(source: source))
            }
        }.value
        switch lookup {
        case .success(let (result, unresolvedTurn)):
            if let unresolvedTurn, !unresolvedProjectLookupTurns.contains(unresolvedTurn) {
                unresolvedProjectLookupTurns = Array((unresolvedProjectLookupTurns + [unresolvedTurn]).suffix(16))
            }
            return .found(result)
        case .failure(let error):
            return .failed(message: String(describing: error))
        }
    }

    /// RR-443: register a project the user named, after they answered
    /// existing or new. Runs only inside the caller's active native user turn,
    /// never in the turn that asked the question, and takes every location
    /// from the shared folder picker. The registry operations are the ones
    /// Add existing project and Create new project use.
    @MainActor
    func registerProjectByVoice(_ request: VoiceProjectRegistration.Request, userAnswer: String,
                                source: [String: String]) async -> ProjectRegistrationReply {
        guard let registry = projectRegistryV2 else {
            return .failed(message: "The Relay Runner project registry is unavailable.")
        }
        guard !voiceProjectRegistrationInFlight else {
            return .failed(message: "A project folder picker is already open. Wait for the user to finish it.")
        }
        guard !userAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              source["source_context_id"] == activeContext.id,
              let binding = assistantSessionStore.binding(for: activeContext),
              binding.transportSessionID == source["provider_session_id"],
              binding.nativeSessionID == source["native_session_id"] else {
            return .failed(message: "register_project requires the current session's active user turn.")
        }
        guard let turnID = await Task.detached(priority: .utility, operation: { Self.activeCanonicalTurnID(source: source) }).value else {
            return .failed(message: "register_project requires the user's active answering turn; it was not found or was cancelled.")
        }
        guard !unresolvedProjectLookupTurns.contains(turnID) else {
            return .failed(message: VoiceProjectRegistration.RequestError.missingUserAnswer.description)
        }

        voiceProjectRegistrationInFlight = true
        defer { voiceProjectRegistrationInFlight = false }
        let message = VoiceProjectRegistration.pickerMessage(for: request)
        let picked: URL? = await withCheckedContinuation { continuation in
            WorkspaceDirectoryPicker.present(
                hideWorkspace: { [weak self] ready in
                    guard let self else { return ready() }
                    self.suspendWorkspaceForProjectPicker(ready)
                },
                presentPanel: { WorkspaceDirectoryPicker.runAppKitDirectoryPanel(message: message) },
                restoreWorkspace: { continuation.resume(returning: $0) }
            )
        }
        defer {
            if programBoardOverlay.isSuspendedForExternalWindow { programBoardOverlay.showWork() }
        }
        guard let picked else {
            return .cancelled(message: "The user closed the folder picker. Nothing was registered.")
        }
        // The picker can stay open a while; a cancelled or superseded turn
        // must not register anything.
        guard await Task.detached(priority: .utility, operation: { Self.activeCanonicalTurnID(source: source) }).value == turnID else {
            return .cancelled(message: "The user's turn ended before a folder was chosen. Nothing was registered.")
        }

        let contextID = source["source_context_id"]
        let result = await Self.performProjectRegistrationWork { () -> (RegisteredProjectV2, ConfirmedProjectScopeToken?) in
            let project = try VoiceProjectRegistration.register(request, pickedFolder: picked, registry: registry)
            let token = try? GeneralSessionAccess.issueToken(
                for: project.lastResolvedPath, requestingContextID: contextID, registry: registry
            )
            return (project, token)
        }
        switch result {
        case .success(let (project, token)):
            invalidateConfirmedProjectScopeIfNeeded()
            syncGeneralSessionProjectAccess()
            refreshWorkspaceActivity(invalidateRoute: true)
            return .registered(project, token: token)
        case .failure(let error):
            surfaceProjectManagementFailure(error)
            return .failed(message: String(describing: error))
        }
    }

    /// The canonical turn id when `source` names the active foreground turn.
    /// Reads the turn ledger without creating a lease (blocks up to 2s).
    private static func activeCanonicalTurnID(source: [String: String]) -> String? {
        guard let reply = try? ProcessManager.contextContinuationAuthority(operation: "capture", source: source),
              reply["status"] as? String == "active",
              let canonical = reply["source"] as? [String: String] else { return nil }
        return canonical["canonical_turn_id"]
    }

    private func surfaceProjectManagementFailure(_ error: Error) {
        statusText = "Project update failed"
        stateMachine.showProgramStatus(
            title: "Project update failed",
            body: String(describing: error)
        )
        syncNotchActivitySurface()
    }

    @MainActor
    func activateProject(pathOrAlias: String, provider: String?, continuation: [String: String]? = nil) async -> ProjectActivationReply {
        let reply = await Task.detached(priority: .utility) {
            do {
                let project = try ProjectResolver.activateProject(
                    matching: pathOrAlias,
                    provider: provider
                )
                return ProjectActivationReply.activated(repoPath: project.repoPath.path)
            } catch {
                return ProjectActivationReply.failed(message: "\(error)")
            }
        }.value
        if case .activated(let repoPath, _) = reply {
            // RR-445: navigation and filtering only. No per-project session is
            // started or focused, and a continuation is not forwarded: the one
            // session already reaches every registered project.
            guard await selectProjectContext(repositoryPath: repoPath, startsSession: false) else {
                return .failed(message: contextSwitchMessage ?? "Project context could not be selected.")
            }
            refreshWorkspaceActivity(invalidateRoute: true)
            var message = browseMessage(name: shownContext.displayName)
            if continuation != nil {
                message += " Nothing was forwarded: this session reaches every registered project, so continue the request here."
            }
            return .activated(repoPath: repoPath, message: message)
        }
        return reply
    }

    /// Reply for a board-only activation of the context the board now shows.
    private func browseMessage(name: String) -> String {
        programBoardOverlay.showWork()
        return "Opened the \(name) board without starting or switching a session."
    }

    @MainActor
    func activateGeneral(continuation: [String: String]? = nil) async -> GeneralActivationReply {
        let selected: Bool
        do {
            guard let registry = projectRegistryV2 else { throw CocoaError(.fileNoSuchFile) }
            // RR-622: preparing general-tasks and issuing its token run Git,
            // so both run off the main thread.
            let token = try await Self.performProjectRegistrationWork { () -> ConfirmedProjectScopeToken in
                let project = try registry.ensureGeneralTasksProject()
                let token = try registry.scopeToken(matching: project.lastResolvedPath)
                guard registry.validateScopeToken(token).isValid else {
                    throw ProjectRegistryV2Service.ServiceError.staleScope(token.projectID)
                }
                return token
            }.get()
            if let continuation {
                let destination = AssistantSessionContext.project(token)
                let id = try reserveContextContinuation(continuation, destination: destination)
                selected = requestContextSelection(destination, continuationID: id)
            } else { selected = await selectGeneralContext(startsSession: false) }
        } catch { return .failed(message: error.localizedDescription) }
        guard selected else {
            return .failed(message: contextSwitchMessage ?? "general could not be selected.")
        }
        refreshWorkspaceActivity(invalidateRoute: true)
        let message = pendingContextSelection != nil
            ? "\(contextSwitchMessage ?? "general selection queued.") Finish the current reply.\(continuation == nil ? "" : " The request is then delivered once to the general session.")"
            : browseMessage(name: shownContext.displayName)
        return .selected(message: message)
    }

    // MARK: - Bridge watchdog

    private var bridgeRecoveryFallbackConfig: AppConfig? {
        guard menuSessionActive else { return nil }
        return activeSessionLaunchConfig ?? config
    }

    private func startBridgeWatchdog() {
        stopBridgeWatchdog()
        refreshBridgeWatchdog()
        bridgeWatchdog = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.refreshBridgeWatchdog()
        }
    }

    private func refreshBridgeWatchdog() {
        wakeSTTPoll()
        guard isRunning, bridgeWatchdogTask == nil else { return }
        let processManager = processManager
        let fallbackConfig = bridgeRecoveryFallbackConfig
        let binding = assistantSessionStore.binding(for: voiceContext)
        let managedProvider = !menuSessionActive && !sessionRegistry.hasLiveSessions && binding?.lifecycle == .interrupted
            ? binding?.managedProcess : nil
        bridgeWatchdogTask = Task { @MainActor [weak self] in
            let sample = await Task.detached(priority: .utility) {
                let daemon = processManager.bridgeDaemonLiveness()
                let daemonAlive = daemon.result == .alive
                let process = daemonAlive ? nil : ProcessManager.recordedBridgeProcessLiveness()
                let consumerAlive = daemonAlive && processManager.bridgeConsumerAlive()
                return BridgeWatchdogSample(
                    daemonAlive: daemonAlive,
                    bridgeProcessAlive: process?.result == .alive,
                    livenessUnknown: daemon.result == .unknown || process?.result == .unknown,
                    failedProbes: Self.uniqueProbes(daemon.failedProbes + (process?.failedProbes ?? [])),
                    consumerAlive: consumerAlive,
                    hasSessionContext: processManager.bridgeRecoveryContext(
                        fallbackConfig: fallbackConfig
                    ) != nil,
                    pendingDeliveryState: processManager.pendingVoiceCommandDeliveryState(),
                    stopRequested: processManager.bridgeStopRequested(),
                    managedProviderState: managedProvider.map { (process: $0, state: $0.state()) }
                )
            }.value
            guard let self else { return }
            self.bridgeWatchdogTask = nil
            guard !Task.isCancelled, self.isRunning else { return }
            self.applyBridgeWatchdogSample(sample)
        }
    }

    private func applyBridgeWatchdogSample(_ sample: BridgeWatchdogSample) {
        // The update preflight can take longer than the bridge launch grace.
        guard pendingSessionLaunchID == nil else { return }
        bridgeManagedProviderState = sample.managedProviderState
        reconcileAssistantContext()
        guard pendingSessionLaunchID == nil else { return }
        // A stale/external bridge cannot silently choose the conversation's
        // project. The chooser or Start Session establishes that authority.
        if !menuSessionActive, sample.daemonAlive, !bridgeMatchesActiveContext {
            bridgeAliveCache = false
            return
        }
        let daemonAlive = sample.daemonAlive
        let consumerAlive = sample.consumerAlive
        let hasSessionContext = sample.hasSessionContext
        let pendingDeliveryState = sample.pendingDeliveryState
        let pendingDeliveryTimedOut = pendingDeliveryState == .timedOut
        let alive = ProcessManager.relaySessionAlive(
            daemonAlive: daemonAlive,
            consumerAlive: consumerAlive,
            hasSessionContext: hasSessionContext
        )
        let wasAlive = bridgeAliveCache
        let elapsed = Date().timeIntervalSince(sessionStartTime)
        let now = Date()
        bridgeLivenessHistory.record(
            daemonAlive: daemonAlive,
            livenessUnknown: sample.livenessUnknown,
            bridgeProcessAlive: sample.bridgeProcessAlive,
            now: now
        )
        bridgeLivenessFailedProbes = sample.failedProbes
        let action = Self.bridgeWatchdogAction(
            menuSessionActive: menuSessionActive,
            daemonAlive: daemonAlive,
            consumerAlive: consumerAlive,
            hasSessionContext: hasSessionContext,
            wasAlive: wasAlive,
            sessionBridgeSeen: sessionBridgeSeen,
            elapsedSinceSessionStart: elapsed,
            pendingDeliveryTimedOut: pendingDeliveryTimedOut,
            pendingDeliveryState: pendingDeliveryState,
            stopRequested: sample.stopRequested,
            recoverySuppressed: bridgeRecoverySuppressedForUpdate,
            bridgeProcessAlive: sample.bridgeProcessAlive,
            bridgeUnreachableFor: bridgeLivenessHistory.unreachableFor(now: now),
            livenessUnknown: sample.livenessUnknown,
            consecutiveDeadSamples: bridgeLivenessHistory.consecutiveDeadSamples
        )
        surfaceInboxRecoveryBlockerIfNeeded()

        if alive != wasAlive {
            refreshWorkspaceActivity(invalidateRoute: true)
        }

        switch action {
        case .reapOrphan:
            NSLog("[AppState] Relay bridge orphaned before any active session, killing")
            processManager.killBridge()
            bridgeAliveCache = false
            menuSessionActive = false
            activeSessionLaunchConfig = nil
            activeSessionProjectScopeToken = nil
            projectScopeCoordinator.cancel()
            sessionBridgeSeen = false
            activeSessionSuppressesStartupGreeting = false
            statusText = "Ready"
            return
        case .keepDaemon:
            // A busy Codex/Claude turn can stop touching the consumer
            // heartbeat while git/build work continues. A completed Codex
            // App turn can also leave a valid context-backed daemon idle.
            // Keep that session alive so TTS, the board, and queued voice
            // input can recover.
            bridgeAliveCache = true
            if !menuSessionActive || activeProviderInteractiveReady {
                statusText = "Session"
            } else {
                statusText = "Starting session"
            }
            return
        case .voiceCommandQueued:
            bridgeAliveCache = true
            if statusText != Self.voiceCommandQueuedPresentation.statusText,
               surfacedInboxRecoveryBlocker == nil {
                surfaceVoiceCommandQueued()
            }
        case .waitForConsumer:
            bridgeAliveCache = true
            if statusText != "Voice command waiting" {
                surfaceVoiceCommandWaiting()
            }
            return
        case .waitForLaunch:
            bridgeAliveCache = true
            return
        case .awaitLivenessConfirmation:
            // RR-465: one dead or unknown sample leaves the session as it is.
            return
        case .recoverDaemon:
            bridgeAliveCache = false
            let reason = pendingDeliveryTimedOut
                ? "voice-delivery-timeout"
                : (wasAlive ? "bridge-lost" : "menu-session-lost")
            if startBridgeRecovery(reason: reason) {
                return
            }
            NSLog("[AppState] Bridge died but no recovery context was available")
            menuSessionActive = false
            activeSessionLaunchConfig = nil
            activeSessionProjectScopeToken = nil
            projectScopeCoordinator.cancel()
            sessionBridgeSeen = false
            activeSessionSuppressesStartupGreeting = false
            surfaceBridgeRecoveryFailure(reason: reason)
            return
        case .markDead:
            bridgeAliveCache = false
        case .alive:
            bridgeAliveCache = true
            if menuSessionActive {
                statusText = activeProviderInteractiveReady ? "Session" : "Starting session"
            }
        }

        // Track externally-started bridges (e.g. /relay-bridge)
        if alive,
           action != .voiceCommandQueued,
           !menuSessionActive,
           statusText != "Session" {
            statusText = "Session"
            // External /relay-bridge counts as the first session run
            // for onboarding purposes — same as the menu Start Session
            // path. Without this, a user who only ever uses the slash
            // command would keep seeing the All Set re-prompt.
            onboarding.markSessionRun()
        }

        if alive {
            sweepReadyTicketsForActiveProject(
                trigger: wasAlive ? "bridge-watchdog" : "bridge-reconnect"
            )
        }

        if alive {
            // Legacy parent-permission metadata is ignored. Relay Runner
            // now hosts Relay Actions/Vision gated calls in the app
            // process, so Accessibility and Screen Recording belong to
            // Relay Runner rather than the agent parent.
            if !wasAlive { wizardShownForCurrentBridgeSession = true }
        } else if wasAlive {
            // Bridge died — reset the legacy session flag.
            wizardShownForCurrentBridgeSession = false
        }

        if menuSessionActive && alive {
            sessionBridgeSeen = true
            if let notice = pendingStartupNotice {
                pendingStartupNotice = nil
                showSessionSwitchNotice(notice)
            }
        }

        if wasAlive && !alive && !menuSessionActive {
            // Relay-bridge session ended externally — same idea: update
            // status quietly, let the prompt fire on next Caps Lock.
            NSLog("[AppState] Relay bridge died, reverting to awareness")
            statusText = "Ready"
        }
    }

    private var activeProviderInteractiveReady: Bool {
        switch voiceSession.phase {
        case .running, .external:
            return true
        default:
            return false
        }
    }

    enum BridgeWatchdogAction: Equatable {
        case alive
        case voiceCommandQueued
        case keepDaemon
        case waitForConsumer
        case waitForLaunch
        /// RR-465: the daemon looked dead once or a probe could not run; wait
        /// for the next sample before relaunching it.
        case awaitLivenessConfirmation
        case recoverDaemon
        case reapOrphan
        case markDead
    }

    /// RR-465: watchdog liveness across samples. A single failed probe under
    /// memory pressure is not a dead bridge, and an unknown sample never
    /// counts as dead.
    struct BridgeLivenessHistory: Equatable {
        static let deadSamplesBeforeRecovery = 2
        private(set) var consecutiveDeadSamples = 0
        private(set) var unreachableSince: Date?

        mutating func record(daemonAlive: Bool, livenessUnknown: Bool, bridgeProcessAlive: Bool, now: Date) {
            guard !daemonAlive else {
                self = BridgeLivenessHistory()
                return
            }
            unreachableSince = unreachableSince ?? now
            consecutiveDeadSamples = livenessUnknown || bridgeProcessAlive ? 0 : consecutiveDeadSamples + 1
        }

        func unreachableFor(now: Date) -> TimeInterval {
            unreachableSince.map { now.timeIntervalSince($0) } ?? 0
        }
    }

    static func uniqueProbes(_ probes: [String]) -> [String] {
        var seen = Set<String>()
        return probes.filter { seen.insert($0).inserted }
    }

    static func bridgeWatchdogAction(
        menuSessionActive: Bool,
        daemonAlive: Bool,
        consumerAlive: Bool,
        hasSessionContext: Bool = false,
        wasAlive: Bool,
        sessionBridgeSeen: Bool,
        elapsedSinceSessionStart: TimeInterval,
        pendingDeliveryTimedOut: Bool = false,
        pendingDeliveryState: ProcessManager.PendingVoiceCommandDeliveryState = .none,
        stopRequested: Bool = false,
        recoverySuppressed: Bool = false,
        bridgeProcessAlive: Bool = false,
        bridgeUnreachableFor: TimeInterval = 0,
        livenessUnknown: Bool = false,
        consecutiveDeadSamples: Int = BridgeLivenessHistory.deadSamplesBeforeRecovery
    ) -> BridgeWatchdogAction {
        if stopRequested {
            return daemonAlive ? .reapOrphan : .markDead
        }
        if recoverySuppressed {
            return .markDead
        }
        if daemonAlive && consumerAlive {
            if pendingDeliveryState == .waiting {
                return .voiceCommandQueued
            }
            return .alive
        }
        let deliveryTimedOut = pendingDeliveryTimedOut || pendingDeliveryState == .timedOut
        if daemonAlive && !consumerAlive {
            if deliveryTimedOut {
                return (menuSessionActive || wasAlive || hasSessionContext) ? .waitForConsumer : .reapOrphan
            }
            return (menuSessionActive || wasAlive || hasSessionContext) ? .keepDaemon : .reapOrphan
        }
        // RR-447: a relaunch kills a bridge that is only slow to answer while
        // the provider resumes, and interrupts capture and speech. Keep a live
        // bridge process through a bounded grace instead.
        // RR-465: relaunch only after two consecutive dead samples, or once
        // the grace has elapsed; a probe that could not run proves nothing.
        let recovery: BridgeWatchdogAction
        if bridgeUnreachableFor >= liveBridgeUnreachableGrace {
            recovery = .recoverDaemon
        } else if bridgeProcessAlive {
            recovery = .keepDaemon
        } else if livenessUnknown || consecutiveDeadSamples < BridgeLivenessHistory.deadSamplesBeforeRecovery {
            recovery = .awaitLivenessConfirmation
        } else {
            recovery = .recoverDaemon
        }
        if menuSessionActive {
            if sessionBridgeSeen || elapsedSinceSessionStart > sessionBridgeLaunchGrace {
                return recovery
            }
            return .waitForLaunch
        }
        if hasSessionContext && wasAlive {
            return recovery
        }
        return .markDead
    }

    enum RecordingStartBridgeAction: Equatable {
        case allowRecording
        case waitForBridgeRecovery
        case recoverBridge
        case promptForSession
        case waitForPendingCommand
        case waitForConsumer
    }

    static func recordingStartBridgeAction(
        bridgeRecoveryInFlight: Bool,
        daemonAlive: Bool,
        consumerAlive: Bool,
        hasSessionContext: Bool,
        pendingDeliveryState: ProcessManager.PendingVoiceCommandDeliveryState,
        bridgeProcessAlive: Bool = false
    ) -> RecordingStartBridgeAction {
        if bridgeRecoveryInFlight {
            return .waitForBridgeRecovery
        }
        if !daemonAlive {
            // RR-447: a recording never relaunches a bridge process that still
            // runs; the watchdog owns its bounded recovery.
            if bridgeProcessAlive, hasSessionContext {
                return .waitForBridgeRecovery
            }
            return hasSessionContext ? .recoverBridge : .promptForSession
        }
        if pendingDeliveryState == .timedOut {
            return .waitForPendingCommand
        }
        if !consumerAlive {
            return hasSessionContext ? .waitForConsumer : .promptForSession
        }
        return .allowRecording
    }

    /// How long a session start owns its bridge launch before the watchdog
    /// may recover a bridge it has not yet seen.
    static let sessionBridgeLaunchGrace: TimeInterval = 90

    /// RR-468: while a session start is still bringing up its bridge, a
    /// recovery launch would race it and leave two bridges on the mic.
    static func bridgeRecoveryDeferredForSessionStart(
        sessionLaunchPending: Bool,
        menuSessionActive: Bool,
        sessionBridgeSeen: Bool,
        elapsedSinceSessionStart: TimeInterval
    ) -> Bool {
        sessionLaunchPending
            || (menuSessionActive && !sessionBridgeSeen && elapsedSinceSessionStart <= sessionBridgeLaunchGrace)
    }

    /// RR-468: the spool of the app-owned session the voice bridge serves;
    /// nil for a manual or external-terminal session on the legacy /tmp files.
    private var appOwnedVoiceSpool: VoiceSessionSpool? {
        voiceContextID.flatMap { sessionRegistry.spool(for: $0) }.flatMap { $0.isLegacy ? nil : $0 }
    }

    /// RR-465: which liveness probes failed, for the `bridge_recovery` event.
    static func probeSummary(_ failedProbes: [String]) -> String {
        failedProbes.isEmpty ? "none" : failedProbes.joined(separator: ",")
    }

    @discardableResult
    private func startBridgeRecovery(reason: String) -> Bool {
        if bridgeRecoverySuppressedForUpdate { return false }
        if processManager.bridgeStopRequested() { return false }
        if bridgeRecoveryInFlight { return true }
        if Self.bridgeRecoveryDeferredForSessionStart(
            sessionLaunchPending: pendingSessionLaunchID != nil,
            menuSessionActive: menuSessionActive,
            sessionBridgeSeen: sessionBridgeSeen,
            elapsedSinceSessionStart: Date().timeIntervalSince(sessionStartTime)
        ) {
            NSLog("[AppState] Voice bridge recovery deferred reason=\(reason): the session start still owns the bridge launch")
            return true
        }
        guard let baseContext = processManager.bridgeRecoveryContext(fallbackConfig: bridgeRecoveryFallbackConfig) else {
            return false
        }
        guard AssistantSessionStore.samePath(baseContext.workingDirectory, voiceContext.workingDirectory) else { return false }
        let sessionID = ContinuityRecoveryRequest.projectSessionIdentifier(
            repositoryPath: baseContext.workingDirectory
        )
        let appOwnedSpool = appOwnedVoiceSpool
        let context = ProcessManager.BridgeRecoveryContext(
            workingDirectory: baseContext.workingDirectory,
            provider: baseContext.provider,
            recoveryGeneration: continuityRecoveryGenerationBySession[sessionID],
            continuityRecoveryPending: reason.hasPrefix("continuity-"),
            sessionScope: voiceContext.kind.rawValue,
            generalFilesRoot: AssistantSessionStore.filesDirectory.path,
            preservesContextAuthorization: true,
            // RR-468: the fallback config carries no spool; an app-owned
            // session's own spool keeps the bridge out of legacy /tmp mode.
            spoolDirectory: baseContext.spoolDirectory ?? appOwnedSpool?.directory,
            appOwnedSession: appOwnedSpool != nil
        )
        let now = Date()
        if now.timeIntervalSince(lastBridgeRecoveryAt) < Self.bridgeRecoveryCooldown {
            return true
        }

        bridgeRecoveryInFlight = true
        lastBridgeRecoveryAt = now
        sentVoiceFocus = []
        statusText = "Session reconnecting"
        NSLog("[AppState] Relaunching voice bridge daemon for \(context.workingDirectory) reason=\(reason)")
        // RR-447: app logs are not retained, so keep the restart trigger.
        RelayDiagnostics.shared.record(
            process: "app",
            phase: "bridge_recovery",
            outcome: "started",
            provider: context.provider.flatMap { RelayDiagnostics.allowedProviders.contains($0) ? $0 : nil },
            summary: "reason=\(reason) bridge_seen=\(sessionBridgeSeen) probe=\(Self.probeSummary(bridgeLivenessFailedProbes))"
        )

        let processManager = self.processManager
        let suppressStartupGreeting = Self.bridgeRecoverySuppressesGreeting(
            sessionSuppressesGreeting: activeSessionSuppressesStartupGreeting,
            sessionBridgeSeen: sessionBridgeSeen
        )
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let recovered = processManager.relaunchBridgeDaemon(
                context: context,
                suppressStartupGreeting: suppressStartupGreeting
            )
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.bridgeRecoveryInFlight = false
                if self.processManager.bridgeStopRequested() {
                    if recovered {
                        self.processManager.killBridge(stopRequested: true)
                    }
                    self.bridgeAliveCache = false
                    self.menuSessionActive = false
                    self.activeSessionLaunchConfig = nil
                    self.activeSessionProjectScopeToken = nil
                    self.projectScopeCoordinator.cancel()
                    self.sessionBridgeSeen = false
                    self.activeSessionSuppressesStartupGreeting = false
                    self.statusText = "Ready"
                    NSLog("[AppState] Voice bridge recovery ignored because session stop was requested")
                    return
                }
                if recovered {
                    self.bridgeAliveCache = true
                    self.sessionStartTime = Date()
                    self.sessionBridgeSeen = false
                    self.statusText = "Session"
                    NSLog("[AppState] Voice bridge daemon recovery succeeded")
                } else {
                    self.bridgeAliveCache = false
                    self.menuSessionActive = false
                    self.activeSessionLaunchConfig = nil
                    self.activeSessionProjectScopeToken = nil
                    self.projectScopeCoordinator.cancel()
                    self.sessionBridgeSeen = false
                    self.activeSessionSuppressesStartupGreeting = false
                    self.surfaceBridgeRecoveryFailure(reason: reason)
                    NSLog("[AppState] Voice bridge daemon recovery failed")
                }
            }
        }
        return true
    }

    static func bridgeRecoveryFailurePresentation(reason: String) -> BridgeRecoveryFailurePresentation {
        let detail = reason == "voice-delivery-timeout"
            ? "a voice delivery timeout"
            : "the bridge stopped responding"
        return BridgeRecoveryFailurePresentation(
            statusText: "Voice bridge recovery failed",
            title: "Voice command not delivered",
            body: (
                "Relay Runner could not recover the active voice bridge after \(detail). "
                + "Start a new session before speaking again."
            )
        )
    }

    private func surfaceBridgeRecoveryFailure(reason: String) {
        if voiceSession.phase == .running {
            voiceSession.end()
        }
        let presentation = Self.bridgeRecoveryFailurePresentation(reason: reason)
        statusText = presentation.statusText
        stateMachine.showProgramStatus(title: presentation.title, body: presentation.body)
        syncNotchActivitySurface()
    }

    private func surfaceVoiceCommandWaiting() {
        statusText = "Voice command waiting"
        stateMachine.showProgramStatus(
            title: "Voice command waiting",
            body: "Relay Runner recorded a voice command, but the active Codex or Claude listener has not claimed it yet. Keep the agent turn running, or start a new session before speaking again."
        )
        syncNotchActivitySurface()
    }

    static let voiceCommandQueuedPresentation = ProgramStatusPresentation(
        statusText: "Command queued",
        title: "Command queued",
        body: "Relay Runner is holding the latest voice command until the active Codex or Claude turn can take it. Speak again to replace the queued command."
    )

    private func surfaceVoiceCommandQueued() {
        let presentation = Self.voiceCommandQueuedPresentation
        statusText = presentation.statusText
        stateMachine.showProgramStatus(title: presentation.title, body: presentation.body)
        syncNotchActivitySurface()
    }

    /// RR-563: who speaks a starting session's greeting.
    enum StartupGreetingRoute: Equatable {
        /// No greeting.
        case none
        /// The bridge this launch starts greets as it starts, or (when the
        /// launch keeps the running bridge) the bridge flag decides as before.
        case bridge
        /// The running bridge greets when asked with `__GREET__`.
        case joinedBridge
        /// The new bridge starts silent and is asked with `__GREET__` once the
        /// phone in Remote mode reattaches, so the phone speaks it, not the Mac.
        case afterRemoteDevice
    }

    static func startupGreetingRoute(
        suppressesStartupGreeting: Bool,
        startsVoiceBridge: Bool,
        joinsVoiceBridge: Bool,
        phoneInRemoteMode: Bool
    ) -> StartupGreetingRoute {
        if suppressesStartupGreeting { return .none }
        if joinsVoiceBridge { return .joinedBridge }
        return startsVoiceBridge && phoneInRemoteMode ? .afterRemoteDevice : .bridge
    }

    /// RR-563: the phone's first mode report from the new bridge settles the
    /// held greeting: on, the bridge now routes it to the phone; off, it plays
    /// on the Mac as it would have. RR-565: it plays only once the provider
    /// has passed its launch gate too.
    private func sendHeldRemoteGreeting(after event: RemoteDeviceEvent) {
        guard event.kind == .active || event.kind == .inactive else { return }
        for released in startupGreetings.remoteDeviceSettled() {
            sendStartupGreeting(contextID: released.contextID, key: released.key)
        }
    }

    private func sendStartupGreeting(contextID: String, key: String) {
        guard sessionRegistry.spool(for: contextID)?.key == key else { return }
        _ = SocketClient.bridgeSend("__GREET__:" + key)
    }

    /// A reconnect after the session's bridge was seen is not a new session;
    /// its greeting would pause capture and talk over the user.
    static func bridgeRecoverySuppressesGreeting(
        sessionSuppressesGreeting: Bool,
        sessionBridgeSeen: Bool
    ) -> Bool {
        sessionSuppressesGreeting || sessionBridgeSeen
    }

    static func voicePausedPresentation(commandSeq: Int) -> ProgramStatusPresentation {
        ProgramStatusPresentation(
            statusText: "Voice paused",
            title: "Voice paused",
            body: "Message \(commandSeq) has an uncertain outcome, so later voice messages are held. Open the Workspace and choose Skip uncertain message to continue; check its outcome before repeating it."
        )
    }

    /// RR-447: the Workspace banner is hidden while the user only speaks, so
    /// a new uncertain message also appears once in the notch.
    private func surfaceInboxRecoveryBlockerIfNeeded() {
        let blocker = voiceSession.isEmbeddedProcessRunning ? voiceSession.inboxRecoveryBlocker : nil
        guard blocker != surfacedInboxRecoveryBlocker else { return }
        surfacedInboxRecoveryBlocker = blocker
        guard let blocker else { return }
        let presentation = Self.voicePausedPresentation(commandSeq: blocker.command_seq)
        stateMachine.showProgramStatus(title: presentation.title, body: presentation.body)
        syncNotchActivitySurface()
    }

    private func surfaceVoiceListenerIdle() {
        statusText = "Voice listener idle"
        stateMachine.showProgramStatus(
            title: "Voice listener idle",
            body: "The Relay bridge is still running, but the active Codex or Claude turn is not listening for new voice commands. Start a new session before speaking again."
        )
        syncNotchActivitySurface()
    }

    /// The activation key's state: Control and Option held, or Caps Lock on.
    private func activationKeyIsOn() -> Bool {
        config.stt.holdsToTalk
            ? CapsLockGesture.isHoldChord(CapsLockGesture.modifiersDown())
            : CapsLockGesture.isCapsLockOn()
    }

    /// Any Caps Lock toggle dismisses the prompt. Hold to talk dismisses it on
    /// the next press, so releasing the hold that raised it leaves it showing.
    private func sessionPromptDismissedByActivationKey() -> Bool {
        let wasOn = sessionPromptCapsState
        let isOn = activationKeyIsOn()
        guard config.stt.holdsToTalk else { return isOn != wasOn }
        sessionPromptCapsState = isOn
        return isOn && !wasOn
    }

    private func showSessionPromptIfAllowed(now: Date = Date()) {
        if case .sessionPrompt = stateMachine.state {
            return
        }
        guard sessionPromptGate.shouldShow(now: now) else {
            return
        }
        sessionPromptCapsState = activationKeyIsOn()
        stateMachine.showSessionPrompt()
        updateSTTPollTimer()
    }

    private func stopBridgeWatchdog() {
        bridgeWatchdog?.invalidate()
        bridgeWatchdog = nil
        bridgeWatchdogTask?.cancel()
        bridgeWatchdogTask = nil
    }

    private func sweepReadyTicketsForActiveProject(trigger: String) {
        guard case .project(let project) = workspaceActivitySnapshot.route else { return }
        let token = activeSessionProjectScopeToken
        OrchestratorClient.sweepReadyTickets(
            repoPath: project.repoPath.path,
            trigger: trigger,
            projectScopeToken: token?.repositoryPath == project.repoPath.path ? token?.encodedValue : nil
        )
    }

    /// Read the bus's most-recently-detected parent and open the wizard if
    /// this parent hasn't been onboarded yet. Called from the bridge
    /// watchdog on every tick the bridge is alive (until the per-session flag
    /// flips true). Skips when the bus hasn't yet received a
    /// `parent_detected` (MCP server still booting — the next tick retries),
    /// when the parent was unclassifiable (the wizard has nothing useful to
    /// say — flag set so we don't keep checking), and when the tracker has
    /// recorded an acknowledgement (flag set to stop polling).
    private func surfaceParentWizardIfNeeded() {
        guard let bus = actionsBus else { return }
        let controller = parentOnboardingController
        Task { [weak self] in
            guard let self else { return }
            // Parent unknown yet — leave the flag false so the next tick retries.
            guard let parent = await bus.currentParent() else { return }
            await MainActor.run {
                // We have a parent. Settle this session one way or another
                // so the watchdog stops polling.
                self.wizardShownForCurrentBridgeSession = true
                if parent == "unknown" { return }
                if ParentOnboardingTracker.isOnboarded(parent) { return }
                controller.show(parent: parent)
            }
        }
    }

    // MARK: - Overlay management

    private func startOverlay() {
        guard overlayController == nil else { return }

        // State event bus (listens for voice service state)
        let bus = StateEventBus(
            stateMachine: stateMachine,
            shouldHandleServiceEvent: { [weak self] source, tutorial in
                guard let self else { return false }
                return Self.shouldHandleServiceEvent(
                    source: source,
                    tutorial: tutorial,
                    tutorialActive: self.onboarding.isSessionControlsTutorialActive
                )
            },
            onServiceEvent: { [weak self] source, state, text, tutorial in
                self?.handleOnboardingTutorialServiceEvent(
                    source: source,
                    state: state,
                    text: text,
                    tutorial: tutorial
                )
                if source == "tts", state == "speaking", !tutorial { self?.followSpeakingAgent() }
                if source == "tts", state == "play_refused" { self?.showSessionSwitchNotice(.takingNotes) }
                // RR-617: the links in a reply get cards under the notch.
                if source == "tts", state == "message_waiting" || state == "speaking", !tutorial, let text {
                    self?.showReplyLinks(in: text)
                }
            },
            onRecoveryAction: { [weak self] request in
                self?.performContinuityRecoveryAction(request)
                    ?? .failed("component_action_unavailable")
            },
            onRemoteDeviceEvent: { [weak self] event in
                // RR-556: the Workspace chat is a bridge device, not a phone.
                guard event.deviceID != AgentChatLink.deviceID else { return }
                self?.remoteDeviceSession.apply(event)
                self?.sendHeldRemoteGreeting(after: event)
            },
            onRemoteAgentStart: { [weak self] agent in
                self?.startAgentForRemoteMessage(agent)
            },
            onTraceEvent: { [weak self] trace in
                self?.agentChat.receive(trace)
            }
        )
        eventBus = bus
        Task { await bus.start() }
        startAgentChat()

        // Relay Actions confirmation bus (request/reply socket between the
        // RelayActionsMCP helper and the menu-bar app — drives perimeter
        // glow + double-tap confirmation for propose_action).
        //
        let actions = ActionsConfirmBus(
            stateMachine: stateMachine,
            onParentPermissionRevoked: { _, _ in
                // Compatibility with older helper binaries. Current helpers
                // forward gated work to the app, so parent revocation is not
                // actionable.
            },
            onToggleBoard: { [weak self] in
                guard let self else { return }
                await MainActor.run {
                    _ = self.toggleBoard(recognizedAt: CACurrentMediaTime())
                }
            },
            onActivateProject: { [weak self] pathOrAlias, provider, continuation in
                guard let self else {
                    return .failed(message: "Relay Runner app state is unavailable.")
                }
                return await self.activateProject(pathOrAlias: pathOrAlias, provider: provider, continuation: continuation)
            },
            onActivateGeneral: { [weak self] continuation in
                guard let self else { return .failed(message: "Relay Runner app state is unavailable.") }
                return await self.activateGeneral(continuation: continuation)
            },
            onProjectScopeToken: { [weak self] project, contextID in
                guard let self else { return .failed(message: "Relay Runner app state is unavailable.") }
                return await self.issueGeneralSessionScopeToken(project: project, contextID: contextID)
            },
            onFindProject: { [weak self] name, source in
                guard let self else { return .failed(message: "Relay Runner app state is unavailable.") }
                return await self.findProjectByName(name, source: source)
            },
            onRegisterProject: { [weak self] request, answer, source in
                guard let self else { return .failed(message: "Relay Runner app state is unavailable.") }
                return await self.registerProjectByVoice(request, userAnswer: answer, source: source)
            },
            onHostedToolPermissionMissing: { [weak self] kind, purpose in
                guard let appState = self else { return }
                await MainActor.run {
                    appState.requestPermissionSetup(kind, source: .hostedTool, purpose: purpose)
                }
            }
        )
        actionsBus = actions
        Task { await actions.start() }

        // RR-456: the Relay Remote session-control socket, live while the app
        // runs so a paired phone can start a session when none is running.
        // RR-459: the same socket carries Relay App's commands.
        let controlHost = remoteSessionControlHost()
        let control = RelaySessionControl(host: controlHost)
        // RR-588: images, GIFs and videos agents send the phone wait here.
        let media = RelayRemoteMedia()
        // RR-635: the Mac's Agents chat shows what the phone's does.
        media.stored = { [weak self] header, file in
            guard let library = self?.agentChat.mediaLibrary,
                  let filed = library.record(header, from: file) else { return }
            DispatchQueue.main.async {
                self?.agentChat.receiveMedia(filed.media, text: filed.text, agentSlug: header.agent)
            }
        }
        // A command the phone sent, such as /context, answers it with what it printed.
        agentChat.sendToPhone = { agent, command, output in
            let title = String(command.prefix(RelayRemoteSnippet.titleLimit))
            var text = output
            while text.utf8.count > RelayRemoteSnippet.maxBytes { text.removeLast() }
            guard var snippet = try? RelayRemoteSnippet(text: text, title: title, language: nil) else { return }
            snippet.report = AgentChatCommandReport.parse(output)
            Task { _ = try? await media.send(snippet, agent: agent.slug) }
        }
        let commands = MainActor.assumeIsolated {
            RelayAppCommands(host: relayAppCommandHost(), session: control, remote: RelayRemoteController.shared,
                             media: media)
        }
        // The phone's `/` and `$` menu lists what the Mac's chat does.
        let commandCatalog: @Sendable (String) async -> [CommandEntry] = { [weak self] slug in
            guard let agent = SessionAgent(rawValue: slug) else { return [] }
            let place = await MainActor.run { [weak self] () -> (GeneralConfig.AgentProvider, String?)? in
                guard let self else { return nil }
                let directory = self.liveContextID(of: agent).flatMap { self.sessionRegistry.sessions[$0]?.workingDirectory }
                return (self.config.general.provider, directory ?? self.embeddedTerminal.workingDirectory)
            }
            guard let place else { return [] }
            return AgentChatCommandCatalog.commands(provider: place.0, workingDirectory: place.1).map {
                CommandEntry(trigger: String($0.trigger), name: $0.name, detail: $0.detail)
            }
        }
        // RR-644: the chat's question, approval, picker and panel cards on the phone.
        let promptCards = AgentPromptRemotePublisher()
        promptCards.chat = agentChat
        agentChat.onPromptCardChange = { [weak promptCards] agent, card in promptCards?.update(card, for: agent) }
        // `/work-style` in the chat reads and saves the agent's Settings card.
        agentChat.currentWorkStyle = { [weak self] agent in self?.config.agents[agent].workStyle ?? .auto }
        agentChat.changeWorkStyle = { [weak self] style, agent in self?.setWorkStyle(style, for: agent) }
        // Each agent's tool calls, working row, to-do list, context and 5-hour limit on the phone.
        let agentWork = AgentWorkRemotePublisher()
        agentWork.chat = agentChat
        agentWork.workingDirectory = { [weak self] agent in
            guard let self else { return nil }
            return MainActor.assumeIsolated {
                self.liveContextID(of: agent).flatMap { self.sessionRegistry.sessions[$0]?.workingDirectory }
            }
        }
        // RR-668: and the rows of its chat, so the phone's chat is the same one.
        let chatRows = AgentChatRowPublisher()
        chatRows.chat = agentChat
        chatRows.workingDirectory = agentWork.workingDirectory
        agentChat.onRefresh = { [weak agentWork, weak chatRows] in
            chatRows?.refresh()
            agentWork?.refresh()
        }
        // RR-672: a recording from the phone becomes a note beside the running agents.
        let recordingPipeline = RelayRemoteRecordings.Pipeline.live(
            notetakerIsBusy: { [weak self] in await MainActor.run { [weak self] in self?.meetingNoteSnapshot.phase.isMakingANote ?? false } },
            model: { [weak self] in await MainActor.run { [weak self] in self?.config.stt.model ?? "" } },
            provider: { [weak self] in await MainActor.run { [weak self] in self?.config.general.provider.rawValue } })
        let sessionControl = RelaySessionControlServer(
            control: control, commands: commands, workspace: .live(projects: controlHost.projects),
            notes: .live(), recordings: RelayRemoteRecordings(pipeline: recordingPipeline), media: media,
            linkPreviews: .shared, commandCatalog: commandCatalog, promptCards: promptCards, agentWork: agentWork,
            chatRows: chatRows)
        sessionControl.onRemoteModeOn = { [weak self] in self?.keepAwakeForRemoteMode() }
        do {
            try sessionControl.start()
            sessionControlServer = sessionControl
            remoteSessionControl = control
            // RR-649: an orb's tool, moment or state reaches the phone at once.
            AgentOrbCues.shared.onChange = { [weak self] in self?.scheduleOrbStatePush() }
        } catch {
            NSLog("[AppState] Relay Remote session control unavailable: \(error)")
        }
        // Wire CapsLockGesture's modal yes/no resolution back to the bus.
        // Gesture handler runs on the main thread; bridge to the actor via Task.
        sttEngine?.wireConfirmationGate(stateMachine: stateMachine) { [weak actions] confirmed in
            Task { _ = await actions?.resolveLatest(confirmed: confirmed) }
        }

        // Overlay controller (panel + glow + pill)
        let oc = OverlayController(config: config.awareness)
        oc.holdsToTalk = config.stt.holdsToTalk
        oc.start(stateMachine: stateMachine)
        overlayController = oc

        // Workspace overlay — its in-app key handling (Esc, Command-T/W)
        // needs no permission, so it is always installed. Esc dismissal from
        // other apps also needs a global key grant: Input Monitoring or, for
        // existing installs, Accessibility (RR-517). The double-tap Shift
        // board trigger is emitted by the STT gesture monitor in voice mode
        // and by the note gesture monitor while taking notes.
        programBoardOverlay.installKeyMonitors(
            keyMonitoring: PermissionKind.keyMonitoringStatus(permissions.status(for:))
        )
        programBoardOverlay.setThemeResolver { [weak self] in
            guard let state = self?.stateMachine.state else { return nil }
            if case .actionGlow = state { return .stt }
            return state.particleTheme
        }
        programBoardOverlay.setNoSessionHandler { [weak self] in
            self?.showSessionPromptIfAllowed()
        }
        programBoardOverlay.setLoadingStateHandler { [weak self] loadingState in
            self?.setProgramBoardLoadingState(loadingState)
        }
        programBoardOverlay.setSettingsContentProvider { [weak self] in
            guard let self else { return nil }
            return AnyView(WorkspaceSettingsPanel(
                appState: self,
                onOpenExternalWindow: { [weak self] in
                    self?.suspendWorkspaceForExternalWindow()
                }
            ))
        }
        programBoardOverlay.setTerminalContentProvider { [weak self] _ in
            guard let self else { return nil }
            return AnyView(WorkspaceTerminalPanel(appState: self))
        }
        programBoardOverlay.pmTabShortcutHandler = { [weak self] shortcut, showing in
            MainActor.assumeIsolated {
                self?.performPMTabShortcut(shortcut, terminalTabShowing: showing) ?? false
            }
        }
        programBoardOverlay.setTerminalFocusProvider(
            hasFocus: { [weak self] in self?.embeddedTerminal.hasTerminalFocus ?? false },
            focus: { [weak self] in self?.focusTerminalPanel() }
        )
        // Perimeter overlay (purple band on every screen while
        // .actionGlow is active; pulses while a confirmation is pending).
        let perimeter = PerimeterOverlayManager()
        perimeter.start(stateMachine: stateMachine)
        perimeterOverlay = perimeter
        startNotchActivityPolling()
        syncNotchStatusSurface()

        // Poll STT engine state → state machine (STT is in-process, no socket needed)
        sttPollPass = { [weak self] in
            guard let self, let engine = self.sttEngine else { return }
            // Re-assert live ownership, never infer it from a retained tutorial screen.
            self.syncCommandCaptureOwnership()

            // RR-640: a finished dictation is typed at the cursor here, on the
            // main thread. Its text is published before its recording ends,
            // so a taken text means the dictation is over.
            let dictatedText = engine.takeFieldDictatedText()
            let recordingState = engine.recordingState
            let nowRecording = recordingState.isRecording && dictatedText == nil
            let dictating = recordingState.isFieldDictating && dictatedText == nil
            if let dictatedText {
                self.stateMachine.showDictationOutcome(self.dictationInserter.insert(dictatedText))
            }
            if dictating, case .sessionPrompt = self.stateMachine.state {
                // Dictation needs no session: the prompt gives way to it.
                self.stateMachine.dismissSessionPrompt()
            }
            // A dictation never reaches an agent, so it skips the bridge checks.
            let justStartedRecording = nowRecording && !self.wasRecording && !dictating
            let captureOwnerRequested =
                engine.captureOwnerRequestedSerial != self.observedCaptureOwnerRequestedSerial
            self.observedCaptureOwnerRequestedSerial = engine.captureOwnerRequestedSerial
            self.publishOnboardingTutorialSTTEvents(from: engine, includeRecordingStart: false)

            // RR-622: each gesture is read and cleared in one step, so one that
            // lands during this tick is kept for the next.
            if let recognizedAt = engine.takeBoardToggleRequest() {
                Self.routeWorkspaceToggleRequest(
                    consumeForTutorial: self.onboarding.shouldConsumeWorkspaceToggleRequest,
                    toggleWorkspace: {
                        _ = self.toggleBoard(recognizedAt: recognizedAt)
                    },
                    completeTutorial: {
                        self.onboarding.noteTutorialWorkspaceToggled()
                    }
                )
            }

            if let direction = engine.takeAgentCycleRequest() {
                self.cycleAgent(direction)
            }

            if engine.deliveredTranscriptSerial != self.followObservedTranscriptSerial {
                self.followObservedTranscriptSerial = engine.deliveredTranscriptSerial
                self.lastTranscriptDeliveredAt = Date()
            }

            // Session prompt: handle responses
            if case .sessionPrompt = self.stateMachine.state,
               !self.onboarding.isSessionControlsTutorialActive {
                if engine.takePlayRequest() != nil {
                    // Double-tap Alt → start new session. RR-523: a gesture
                    // cannot show a menu, so it starts the most recently active agent.
                    self.onboarding.noteTutorialPlaybackRequested()
                    self.stateMachine.dismissSessionPrompt()
                    self.newSession(workingDirectory: self.activeContext.workingDirectory,
                                    agent: self.mostRecentlyActiveAgent)
                } else if self.sessionPromptDismissedByActivationKey() {
                    if engine.isRecording { engine.cancelRecording() }
                    self.stateMachine.dismissSessionPrompt()
                }
                self.wasRecording = nowRecording
                self.syncNotchActivitySurface()
                return
            }

            // No bridge alive: intercept recording and show prompt.
            // Real-time check on each recording start — the cached value
            // can be stale for up to 3s after a bridge dies.
            // Also detect orphaned relay bridges (process alive but no consumer).
            if justStartedRecording && self.onboarding.isSessionControlsTutorialActive {
                self.publishOnboardingTutorialSTTEvents(
                    from: engine,
                    includeRecordingStart: true
                )
            } else if captureOwnerRequested && self.bridgeStartingUp
                        && !self.onboarding.isSessionControlsTutorialActive {
                // The mic stayed closed: nothing is ready to accept a command yet.
                self.stateMachine.showProgramStatus(
                    title: "Session starting up",
                    body: "Relay Runner is still starting the session. Try again once it's ready."
                )
                self.syncNotchActivitySurface()
            } else if justStartedRecording
                        || (captureOwnerRequested && !self.onboarding.isSessionControlsTutorialActive) {
                // An out-of-session gesture never opened the mic; it takes the
                // same real-time bridge check so the session affordance matches.
                let daemonProbe = self.processManager.bridgeDaemonLiveness()
                let bridgeProbeAlive = daemonProbe.result == .alive
                let processProbe = bridgeProbeAlive ? nil : ProcessManager.recordedBridgeProcessLiveness()
                self.bridgeLivenessFailedProbes = Self.uniqueProbes(
                    daemonProbe.failedProbes + (processProbe?.failedProbes ?? []))
                let daemonAlive = bridgeProbeAlive && self.bridgeMatchesActiveContext
                let pendingDeliveryState = self.processManager.pendingVoiceCommandDeliveryState()
                let consumerAlive = daemonAlive && self.processManager.bridgeConsumerAlive()
                let hasSessionContext = self.processManager.bridgeRecoveryContext(
                    fallbackConfig: self.bridgeRecoveryFallbackConfig
                ) != nil
                let bridgeAction = Self.recordingStartBridgeAction(
                    bridgeRecoveryInFlight: self.bridgeRecoveryInFlight,
                    daemonAlive: daemonAlive,
                    consumerAlive: consumerAlive,
                    hasSessionContext: hasSessionContext,
                    pendingDeliveryState: pendingDeliveryState,
                    // RR-465: a probe that could not run never relaunches the bridge.
                    bridgeProcessAlive: daemonProbe.result == .unknown
                        || processProbe.map { $0.result != .dead } ?? false
                )

                switch bridgeAction {
                case .allowRecording:
                    self.bridgeAliveCache = true
                    if justStartedRecording {
                        self.publishOnboardingTutorialSTTEvents(from: engine, includeRecordingStart: true)
                    } else {
                        // A live bridge the watchdog hadn't cached yet: capture
                        // opens now, after the gesture, so ask for a retry.
                        self.stateMachine.showProgramStatus(
                            title: "Voice session connected",
                            body: "The microphone is ready. Press your record key again to speak."
                        )
                        self.syncNotchActivitySurface()
                    }
                case .waitForBridgeRecovery:
                    engine.cancelRecording()
                    self.wasRecording = false
                    self.stateMachine.showProgramStatus(
                        title: "Voice session reconnecting",
                        body: "Relay Runner is recovering the active voice bridge. Try again in a moment."
                    )
                    self.syncNotchActivitySurface()
                    return
                case .waitForPendingCommand:
                    self.bridgeAliveCache = true
                    engine.cancelRecording()
                    self.wasRecording = false
                    self.surfaceVoiceCommandWaiting()
                    return
                case .waitForConsumer:
                    self.bridgeAliveCache = true
                    engine.cancelRecording()
                    self.wasRecording = false
                    self.surfaceVoiceListenerIdle()
                    return
                case .recoverBridge:
                    self.bridgeAliveCache = false
                    let recovering = self.startBridgeRecovery(reason: "recording-start")
                    if !recovering {
                        self.menuSessionActive = false
                        self.activeSessionSuppressesStartupGreeting = false
                        self.showSessionPromptIfAllowed()
                    }
                    engine.cancelRecording()
                    self.wasRecording = false
                    return
                case .promptForSession:
                    self.bridgeAliveCache = false
                    self.menuSessionActive = false
                    self.activeSessionSuppressesStartupGreeting = false
                    self.showSessionPromptIfAllowed()
                    engine.cancelRecording()
                    self.wasRecording = false
                    return
                }
            }

            // Clear stale play requests
            if let (recognizedAt, detectedAt) = engine.takePlayRequest() {
                self.stateMachine.setPlaybackRequested()
                if let detectedAt {
                    engine.recordPlaybackAcknowledgement(
                        detectedAt: detectedAt,
                        acknowledgedAt: Date()
                    )
                }
                if let recognizedAt {
                    let acknowledgementMs = (CACurrentMediaTime() - recognizedAt) * 1_000
                    NSLog("[AppState] Option playback acknowledged in %.1fms", acknowledgementMs)
                }
                let playbackActive: Bool
                switch self.stateMachine.state {
                case .preparing, .speaking:
                    playbackActive = true
                default:
                    playbackActive = false
                }
                if let command = self.onboarding.noteTutorialPlaybackRequested(
                    playbackActive: playbackActive
                ) {
                    switch command {
                    case .play:
                        self.processManager.tutorialTTSCommand("play")
                    case .replay:
                        self.processManager.tutorialTTSCommand("replay")
                    }
                }
            }

            if engine.takeCancellation() {
                self.stateMachine.setCancelled()
                self.onboarding.noteTutorialCancelRequested()
            } else {
                self.stateMachine.updateSTT(
                    isRecording: nowRecording,
                    partial: engine.partialTranscription,
                    dictating: dictating
                )
            }
            self.syncSilentInputNotice(engine.silentInputNotice, recording: nowRecording || dictating)
            self.wasRecording = nowRecording
            self.syncNotchActivitySurface()
        }
        updateSTTPollTimer()
    }

    /// RR-622: the STT poll runs 20 times a second only while something can
    /// change that fast: a session, a recording, the session prompt or
    /// onboarding. Otherwise its timer is paused.
    static func sttPollRunsContinuously(
        hasActiveSession: Bool,
        isRecording: Bool,
        sessionPromptShown: Bool,
        onboardingActive: Bool
    ) -> Bool {
        hasActiveSession || isRecording || sessionPromptShown || onboardingActive
    }

    /// RR-646: shows the silent-microphone notice in the notch once the
    /// recording it arrived during has ended, so the recording's own pill
    /// does not replace it, and takes it down when the engine clears it.
    private func syncSilentInputNotice(_ notice: SilentInputNotice?, recording: Bool) {
        guard notice != shownSilentInputNotice else { return }
        if let notice {
            guard !recording else { return }
            stateMachine.showProgramStatus(title: notice.title, body: notice.body)
        } else if let shown = shownSilentInputNotice,
                  case .programStatus(let title, let body) = stateMachine.state,
                  title == shown.title, body == shown.body {
            stateMachine.dismissProgramStatus()
        }
        shownSilentInputNotice = notice
    }

    /// Starts or pauses the 20 Hz timer to match what is running now.
    private func updateSTTPollTimer() {
        guard sttPollPass != nil else { return }
        let sessionPromptShown: Bool
        if case .sessionPrompt = stateMachine.state { sessionPromptShown = true } else { sessionPromptShown = false }
        let runs = Self.sttPollRunsContinuously(
            hasActiveSession: hasActiveSession,
            isRecording: wasRecording || sttEngine?.isRecording == true,
            sessionPromptShown: sessionPromptShown,
            onboardingActive: onboardingTutorialSpeechActive || onboardingNotchOverrideActive
                || isFirstRunExperienceActive || onboarding.isSessionControlsTutorialActive
        )
        if runs, sttPollTimer == nil {
            sttPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
                self?.runSTTPollPass()
            }
        } else if !runs, let timer = sttPollTimer {
            timer.invalidate()
            sttPollTimer = nil
        }
    }

    private func runSTTPollPass() {
        sttPollPass?()
        agentChat.syncDictation()
        updateSTTPollTimer()
    }

    /// One pass while the timer is paused: the engine asks for it when its
    /// state changes (a gesture, a recording start), and the bridge watchdog
    /// every 3 s so the resting notch and a session started elsewhere are
    /// still noticed.
    private func wakeSTTPoll() {
        guard sttPollTimer == nil else { return }
        runSTTPollPass()
    }

    static func continuityRecoveryDecision(
        for request: ContinuityRecoveryRequest,
        boundary: ContinuityRecoveryBoundary,
        nowMonotonic: Double,
        nowEpoch: Double
    ) -> ContinuityRecoveryDecision {
        typealias Contract = (
            action: ContinuityRecoveryComponentAction,
            incidentPhases: Set<String>,
            commandPhases: Set<String>,
            liveness: Set<String>,
            postcondition: String,
            maxAttempts: Int,
            disruptive: Bool
        )
        let contract: Contract? = switch (request.capability, request.component) {
        case ("reinitialize_speech_capture", "speech_capture"):
            (
                .restartSpeechCapture, ["capture"], ["before_command"],
                ["unhealthy", "confirmed_dead"], "capture_progress_observed", 2, false
            )
        case ("reinitialize_transcription_delivery", "transcription"):
            (
                .restartTranscriptionDelivery, ["transcription", "delivery"],
                ["before_command", "captured", "undelivered"],
                ["unhealthy", "confirmed_dead"], "transcription_completed", 2, false
            )
        case ("restart_bridge", "bridge"):
            (
                .recoverBridge, ["delivery", "component_liveness"], ["none", "undelivered"],
                ["unhealthy", "confirmed_dead"], "bridge_process_alive", 2, true
            )
        case ("reconnect_ipc", "bridge"):
            (
                .recoverBridge, ["delivery", "component_liveness"], ["none", "undelivered"],
                ["unhealthy", "confirmed_dead"], "ipc_connection_restored", 2, true
            )
        case ("restart_daemon", "daemon"):
            (
                .restartDaemon, ["component_liveness"], ["none"],
                ["confirmed_dead"], "daemon_process_alive", 1, true
            )
        case ("reconnect_ipc", "daemon"):
            (
                .restartDaemon, ["component_liveness"], ["none"],
                ["unhealthy", "confirmed_dead"], "ipc_connection_restored", 2, true
            )
        case ("release_dead_ownership", "foreground_provider"):
            (
                .releaseForegroundProviderOwnership, ["provider_turn"], ["in_flight"],
                ["stalled", "confirmed_dead"], "dead_ownership_released", 1, true
            )
        case ("launch_foreground_provider", "foreground_provider"):
            (
                .launchForegroundProvider, ["provider_turn"], ["in_flight"],
                ["stalled", "confirmed_dead"], "provider_process_alive", 1, true
            )
        case ("launch_foreground_provider", "session"):
            (
                .launchForegroundProvider, ["session_liveness"], ["none"],
                ["confirmed_dead"], "provider_process_alive", 1, true
            )
        default:
            nil
        }

        guard let contract else { return .reject("unsupported_component_action") }
        guard request.validationToken == "live_continuity_watch",
              request.exactTargetOwned,
              request.incidentActive,
              request.generationMatches,
              request.commandPhaseMatches
        else { return .reject("stale_recovery_context") }
        guard request.sessionID == boundary.currentSessionID,
              request.recoveryGeneration == boundary.currentRecoveryGeneration
        else { return .reject("stale_recovery_generation") }
        guard contract.incidentPhases.contains(request.incidentPhase),
              contract.commandPhases.contains(request.commandPhase),
              contract.liveness.contains(request.liveness),
              request.expectedPostcondition == contract.postcondition,
              request.attempt <= contract.maxAttempts
        else { return .reject("recovery_contract_mismatch") }
        guard request.idempotencyState == "new",
              !boundary.idempotencyAlreadyApplied
        else { return .reject("idempotency_already_applied") }
        guard request.idempotencyKey == ContinuityRecoveryRequest.idempotencyKey(
                  incidentID: request.incidentID,
                  recoveryGeneration: request.recoveryGeneration,
                  capability: request.capability,
                  component: request.component,
                  sessionID: request.sessionID,
                  commandID: request.commandID
              ) else { return .reject("idempotency_context_mismatch") }
        guard request.cooldownRemaining == 0, !boundary.cooldownActive else {
            return .reject("component_cooldown_active")
        }
        guard request.provider == "none" || request.provider == boundary.provider else {
            return .reject("provider_target_mismatch")
        }
        guard nowMonotonic < request.deadline,
              request.incidentObservedAt <= nowEpoch + 5,
              nowEpoch - request.incidentObservedAt <= 300
        else { return .reject("stale_recovery_deadline") }
        if let commandID = request.commandID {
            guard boundary.currentCommandID == commandID else {
                return .reject("unrelated_command_target")
            }
        }
        let stalledProviderRecovery = request.component == "foreground_provider"
            && request.liveness == "stalled"
            && boundary.stalledProviderTargetOwned
        if request.component == "foreground_provider",
           request.liveness == "stalled",
           !stalledProviderRecovery {
            return .reject("stalled_provider_ownership_not_proven")
        }
        if contract.disruptive && boundary.liveWorkActive && !stalledProviderRecovery {
            return .reject("live_work_active")
        }
        if contract.action == .releaseForegroundProviderOwnership,
           boundary.providerProcessRunning,
           !stalledProviderRecovery {
            return .reject("live_provider_must_not_be_killed")
        }
        if contract.action == .launchForegroundProvider,
           boundary.providerProcessRunning,
           !stalledProviderRecovery {
            return .reject("live_session_must_not_be_replaced")
        }
        return .apply(contract.action)
    }

    private func performContinuityRecoveryAction(
        _ request: ContinuityRecoveryRequest
    ) -> ContinuityRecoveryResponse {
        let now = CACurrentMediaTime()
        let repositoryPath = activeSessionLaunchConfig?.general.working_directory
            ?? config.general.working_directory
        let sessionID = ContinuityRecoveryRequest.projectSessionIdentifier(
            repositoryPath: repositoryPath
        )
        guard let currentGeneration = continuityRecoveryGenerationBySession[sessionID]
        else { return .failed("recovery_generation_unavailable") }
        let nativeCurrentCommandID = ProcessManager.currentRelayCommandID()
        let currentCommandID = nativeCurrentCommandID.map {
            ContinuityRecoveryRequest.opaqueIdentifier(kind: "command", nativeValue: $0)
        }
        let pendingDelivery = processManager.pendingVoiceCommandDeliveryState()
        let providerTurnActive = ProcessManager.foregroundProviderTurnActive()
        let liveWorkActive = providerTurnActive
            || pendingDelivery == .waiting
            || pendingDelivery == .claimed
        let cooldownKey = continuityRecoveryCooldownKey(request)
        let providerTargetKey = continuityProviderTargetKey(request)
        let stalledProviderTargetOwned = request.component == "foreground_provider"
            && request.liveness == "stalled"
            && (
                releasedContinuityProviderTargets.contains(providerTargetKey)
                || (
                    voiceSession.isEmbeddedProcessRunning
                    && ProcessManager.stalledForegroundProviderTurnOwned(
                        commandID: request.commandID,
                        provider: request.provider,
                        recoveryGeneration: request.recoveryGeneration,
                        incidentObservedAt: request.incidentObservedAt
                    )
                )
            )
        let boundary = ContinuityRecoveryBoundary(
            currentSessionID: sessionID,
            currentRecoveryGeneration: currentGeneration,
            currentCommandID: currentCommandID,
            provider: activeSessionLaunchConfig?.general.provider.rawValue
                ?? config.general.provider.rawValue,
            liveWorkActive: liveWorkActive,
            providerProcessRunning: voiceSession.phase.isActive
                || voiceSession.isEmbeddedProcessRunning,
            stalledProviderTargetOwned: stalledProviderTargetOwned,
            bridgeAlive: processManager.bridgeAlive(),
            idempotencyAlreadyApplied: appliedContinuityRecoveryKeys.contains(
                request.idempotencyKey
            ),
            cooldownActive: now < (continuityRecoveryCooldowns[cooldownKey] ?? 0)
        )
        let decision = Self.continuityRecoveryDecision(
            for: request,
            boundary: boundary,
            nowMonotonic: now,
            nowEpoch: Date().timeIntervalSince1970
        )
        guard case let .apply(action) = decision else {
            if case let .reject(code) = decision { return .failed(code) }
            return .failed("component_action_unavailable")
        }

        continuityRecoveryGenerationBySession[sessionID] = request.recoveryGeneration
        let applied: Bool
        switch action {
        case .restartSpeechCapture, .restartTranscriptionDelivery:
            guard isRunning, sttEngine?.isRecording != true else {
                return .failed("live_capture_must_not_be_interrupted")
            }
            restartSTT(reason: "continuity-\(request.capability)")
            applied = true
        case .recoverBridge:
            guard !ProcessManager.foregroundProviderTurnActive() else {
                return .failed("live_work_active")
            }
            applied = startBridgeRecovery(reason: "continuity-\(request.capability)")
        case .restartDaemon:
            Task { [refreshBundledOrchestratorDaemon] in
                _ = await refreshBundledOrchestratorDaemon()
            }
            applied = true
        case .releaseForegroundProviderOwnership:
            guard activeSessionLaunchConfig != nil else {
                return .failed("provider_session_unavailable")
            }
            if request.liveness == "stalled" {
                guard stalledProviderTargetOwned else {
                    return .failed("stalled_provider_ownership_not_proven")
                }
            } else {
                guard !voiceSession.phase.isActive,
                      !ProcessManager.foregroundProviderTurnActive()
                else { return .failed("live_provider_must_not_be_killed") }
            }
            voiceSession.end()
            releasedContinuityProviderTargets.insert(providerTargetKey)
            applied = true
        case .launchForegroundProvider:
            let delivery = processManager.pendingVoiceCommandDeliveryState()
            guard let launch = activeSessionLaunchConfig else {
                return .failed("provider_session_unavailable")
            }
            if request.liveness == "stalled" {
                guard stalledProviderTargetOwned else {
                    return .failed("stalled_provider_ownership_not_proven")
                }
                if voiceSession.phase.isActive || voiceSession.isEmbeddedProcessRunning {
                    voiceSession.end()
                    releasedContinuityProviderTargets.insert(providerTargetKey)
                }
            } else {
                guard !voiceSession.phase.isActive,
                      !voiceSession.isEmbeddedProcessRunning,
                      !ProcessManager.foregroundProviderTurnActive()
                else { return .failed("live_session_must_not_be_replaced") }
            }
            guard (delivery != .waiting && delivery != .claimed)
                    || stalledProviderTargetOwned else {
                return .failed("live_work_active")
            }
            guard let nativeCurrentCommandID,
                  let commandID = request.commandID,
                  ContinuityRecoveryRequest.opaqueIdentifier(
                    kind: "command",
                    nativeValue: nativeCurrentCommandID
                  ) == commandID else {
                return .failed("unrelated_command_target")
            }
            guard let previousProviderSessionID = ProcessManager.currentProviderSessionID(),
                  !previousProviderSessionID.isEmpty else {
                return .failed("provider_session_unavailable")
            }
            let preservesVoiceBridge = processManager.bridgeAlive()
            pendingContinuityProviderReady = ContinuityProviderReadyContext(
                nativeCommandID: nativeCurrentCommandID,
                commandID: commandID,
                provider: request.provider,
                recoveryGeneration: request.recoveryGeneration,
                previousProviderSessionID: previousProviderSessionID,
                providerSessionID: nil,
                appSessionID: nil,
                foregroundGateHandle: nil
            )
            applied = newSession(
                workingDirectory: launch.general.working_directory,
                suppressesStartupGreeting: true,
                recoveryGeneration: request.recoveryGeneration,
                preservesVoiceBridge: preservesVoiceBridge,
                agent: SessionAgent(context: voiceContext)
            )
            if applied {
                releasedContinuityProviderTargets.remove(providerTargetKey)
            } else {
                pendingContinuityProviderReady = nil
            }
        }
        guard applied else { return .failed("component_action_unavailable") }
        appliedContinuityRecoveryKeys.insert(request.idempotencyKey)
        continuityRecoveryCooldowns[cooldownKey] = now + continuityRecoveryCooldown(request)
        return .applied()
    }

    private func embeddedTerminalDidBecomeReady(contextID: String) {
        resumingContextIDs.remove(contextID)
        if let key = startupGreetings.providerReady(contextID: contextID) {
            sendStartupGreeting(contextID: contextID, key: key)
        }
        // RR-534: the phone sees the agent ready, then the bridge learns it
        // may deliver a message held for it.
        noteRemoteAgentReady(contextID: contextID)
        syncVoiceFocus()
        if let readyContext = assistantSessionStore.document.bindings[contextID]?.context {
            do { try assistantSessionStore.mark(.running, context: readyContext) }
            catch { contextSwitchMessage = "Conversation could not be saved: \(error.localizedDescription)" }
        }
        reconcileContextContinuation()
        guard contextID == voiceContextID, let context = pendingContinuityProviderReady else { return }
        pendingContinuityProviderReady = nil
        guard let launch = activeSessionLaunchConfig else { return }
        let sessionID = ContinuityRecoveryRequest.projectSessionIdentifier(
            repositoryPath: launch.general.working_directory
        )
        guard let control = context.controlMessage(
            currentClaimIdentity: ProcessManager.currentRelayClaimIdentity(),
            currentProvider: launch.general.provider.rawValue,
            currentRecoveryGeneration: continuityRecoveryGenerationBySession[sessionID],
            currentProviderSessionID: ProcessManager.currentProviderSessionID()
        ) else { return }
        _ = SocketClient.bridgeSend(control)
    }

    private func continuityRecoveryCooldownKey(_ request: ContinuityRecoveryRequest) -> String {
        "\(request.sessionID)|\(request.component)|\(request.capability)"
    }

    private func continuityProviderTargetKey(_ request: ContinuityRecoveryRequest) -> String {
        [
            request.incidentID,
            request.sessionID,
            request.commandID ?? "none",
            request.provider,
            request.recoveryGeneration,
        ].joined(separator: "|")
    }

    private func continuityRecoveryCooldown(_ request: ContinuityRecoveryRequest) -> Double {
        switch request.capability {
        case "restart_daemon", "launch_foreground_provider": 15
        default: 5
        }
    }

    private func setProgramBoardLoadingState(_ loadingState: ProgramBoardLoadingState) {
        guard programBoardLoadingState != loadingState else { return }
        programBoardLoadingState = loadingState
        syncNotchActivitySurface()
    }

    private func resetObservedTutorialSTTSerials() {
        observedRecordingStartedSerial = 0
        observedSpeechDetectedSerial = 0
        observedDeliveredTranscriptSerial = 0
        observedTutorialTranscriptSerial = 0
        observedCaptureOwnerRequestedSerial = 0
    }

    private func publishOnboardingTutorialSTTEvents(from engine: STTEngine,
                                                   includeRecordingStart: Bool) {
        if includeRecordingStart && engine.recordingStartedSerial > observedRecordingStartedSerial {
            observedRecordingStartedSerial = engine.recordingStartedSerial
            onboarding.noteTutorialRecordingStarted()
        }
        if engine.speechDetectedSerial > observedSpeechDetectedSerial {
            observedSpeechDetectedSerial = engine.speechDetectedSerial
            onboarding.noteTutorialSpeechDetected()
        }
        if engine.deliveredTranscriptSerial > observedDeliveredTranscriptSerial {
            observedDeliveredTranscriptSerial = engine.deliveredTranscriptSerial
            _ = onboarding.noteTutorialRecordingSent()
        }
        if engine.tutorialTranscriptSerial > observedTutorialTranscriptSerial {
            observedTutorialTranscriptSerial = engine.tutorialTranscriptSerial
            if let reply = onboarding.noteTutorialRecordingSent() {
                if processManager.queueTutorialTTS(reply) {
                    onboarding.noteTutorialResponseReady(reply)
                    stateMachine.handleServiceEvent(
                        source: "tts",
                        newState: "message_waiting",
                        text: reply
                    )
                }
            }
        }
    }

    static func shouldHandleServiceEvent(
        source: String,
        tutorial: Bool,
        tutorialActive: Bool
    ) -> Bool {
        guard source == "tts" else { return true }
        return tutorial ? tutorialActive : !tutorialActive
    }

    private func handleOnboardingTutorialServiceEvent(
        source: String,
        state: String,
        text: String?,
        tutorial: Bool
    ) {
        guard source == "tts", tutorial else { return }
        switch state {
        case "message_waiting":
            onboarding.noteTutorialResponseReady(text)
        case "preparing", "speaking":
            onboarding.noteTutorialPlaybackStarted()
        case "idle":
            if let response = onboarding.noteTutorialPlaybackFinished() {
                stateMachine.handleServiceEvent(
                    source: "tts",
                    newState: "message_waiting",
                    text: response
                )
            }
        default:
            break
        }
    }

    private func suspendWorkspaceForExternalWindow() {
        programBoardOverlay.suspendForExternalWindow()
    }

    /// RR-556: the chat's attach button opens the file panel.
    func chooseChatAttachments(completion: @escaping ([URL]) -> Void) {
        programBoardOverlay.chooseChatAttachments(completion: completion)
    }

    /// RR-456: the phone starts a session exactly as the Workspace Start button
    /// does, without raising the Workspace on a Mac nobody may be looking at,
    /// and Stop ends every session as the menu's End Session does.
    private func remoteSessionControlHost() -> RelaySessionControlHost {
        RelaySessionControlHost(
            projects: { [weak self] in
                (self?.registeredProjectsV2() ?? [])
                    .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
                    .map { .init(id: $0.projectID, name: $0.displayName, path: $0.lastResolvedPath,
                                 availability: $0.availability.rawValue) }
            },
            snapshot: { [weak self] in self?.remoteSessionSnapshot ?? .init() },
            start: { [weak self] path, agent in
                guard let self else { return false }
                // RR-523: an older phone build names no agent; that start
                // gets the most recently active one, or Puck.
                return self.newSession(workingDirectory: path, showsWorkspaceOnLaunch: false,
                                       agent: agent ?? self.mostRecentlyActiveAgent)
            },
            stop: { [weak self] in self?.endSession() },
            message: { [weak self] in self?.contextSwitchMessage },
            generalTasksProjectID: { [weak self] in
                (try? self?.projectRegistryV2?.ensureGeneralTasksProject())?.projectID
            },
            config: { [weak self] in self?.relayAppConfig ?? AppConfig() },
            saveConfig: { [weak self] in self?.saveRelayAppConfig($0) }
        )
    }

    /// RR-459: Relay App drives the same paths as the app's own controls:
    /// the session wheel's surfaces, Settings Save, `activate_project` and the
    /// Keep Awake toggle.
    private func relayAppCommandHost() -> RelayAppCommandHost {
        RelayAppCommandHost(weaklyHolding: self)
    }

    var relayAppConfig: AppConfig {
        reloadAgentSettings()
        return config
    }
    func saveRelayAppConfig(_ config: AppConfig) { saveConfig(config) }
    var relayAppKeepAwakeState: KeepAwakeState { keepAwake.state }
    func toggleRelayAppKeepAwake() -> Bool { keepAwake.toggle() }

    var relayAppStatus: [String: Any] {
        let info = Bundle.main.infoDictionary ?? [:]
        return [
            "app": [
                "version": info["CFBundleShortVersionString"] as? String ?? "development",
                "build": info["CFBundleVersion"] as? String ?? "development",
            ],
            "permissions": RelayAppCommands.permissions { [permissions] in permissions.status(for: $0) },
            "relay_remote": [
                "remote_mode": remoteStatusLabel != nil,
                "remote_mode_label": remoteStatusLabel.map { $0 as Any } ?? NSNull(),
            ],
        ]
    }

    var relayAppAgents: [SessionAgent.Status] { agentStatuses }

    /// RR-523: the agent a start that cannot show a menu launches (an older
    /// phone's Remote start, the double-tap session prompt, and through them
    /// the Notetaker hand-off): the most recently active agent, or Puck.
    var mostRecentlyActiveAgent: SessionAgent {
        SessionAgent.mostRecentlyActive(activeContext: assistantSessionStore.activeContext)
    }

    func openRelayAppDestination(_ destination: RelayAppDestination) -> String? {
        guard allowsAppShellAccess else {
            return "Relay Runner is still in first-run setup, so its Workspace and Settings are not available yet."
        }
        if overlayController == nil { startOverlay() }
        switch destination {
        case .workspace: programBoardOverlay.showWork()
        case .notetaker: programBoardOverlay.showNotes()
        case .terminal: programBoardOverlay.showTerminal()
        case .settings(let page):
            if let page { requestedSettingsCategory = page }
            programBoardOverlay.showSettings()
        }
        return nil
    }

    /// RR-609: the session wheel's agent and Notetaker paths, the toggle's
    /// close, Sparkle and the Workspace's diagnostics export.
    func performRelayAppAgentAction(_ action: SessionWheelAgentAction) -> Bool {
        performAgentWheelAction(action)
    }

    var relayAppNotePhase: MeetingNoteCoordinatorPhase { meetingNoteSnapshot.phase }

    func performRelayAppNoteAction(_ action: SessionWheelNoteAction) -> Bool {
        performNoteWheelAction(action)
    }

    var relayAppWorkspaceWindow: RelayAppWorkspaceWindow { programBoardOverlay.relayAppWindow }

    func closeRelayAppWorkspace() { programBoardOverlay.hide() }

    var relayAppUpdateStatus: RelayAppUpdateStatus {
        // Relay App commands run on the main actor.
        MainActor.assumeIsolated {
            RelayAppUpdateStatus(updaterAvailable: updater?.canUpdate ?? false,
                                 availableVersion: updater?.availableVersion,
                                 error: updater?.lastCheckError)
        }
    }

    @MainActor
    func checkRelayAppUpdate() async -> RelayAppUpdateStatus {
        await updater?.refreshUpdateInformation()
        return relayAppUpdateStatus
    }

    func installRelayAppUpdate() -> String? {
        MainActor.assumeIsolated {
            guard let updater, updater.canUpdate else { return RelayAppCommands.updaterUnavailable }
            updater.checkForUpdates()
            return nil
        }
    }

    /// RR-617: the card under the notch, made on the main actor when first needed.
    @MainActor
    private var notchCard: NotchCardController {
        if let existing = notchCardStorage as? NotchCardController { return existing }
        let created = NotchCardController()
        notchCardStorage = created
        return created
    }

    /// RR-617: `send_snippet` shows the snippet under the notch, never spoken.
    func showRelayAppSnippet(_ snippet: RelayRemoteSnippet, agent: SessionAgent?) {
        Task { @MainActor [weak self] in self?.notchCard.showSnippet(snippet, agent: agent) }
    }

    /// `open_in_browser`: the page in `agent`'s browser pane, or the shown agent's.
    func openRelayAppBrowser(_ url: URL, agent: SessionAgent?) {
        Task { @MainActor [weak self] in self?.openInAgentBrowser(url, agent: agent) }
    }

    /// RR-617: a reply's web links, as cards under the notch.
    func showReplyLinks(in text: String) {
        guard !WebLinks.find(in: text).isEmpty else { return }
        Task { @MainActor [weak self] in self?.notchCard.showReplyLinks(in: text) }
    }

    @MainActor
    func exportRelayAppDiagnostics() async -> Result<URL, RelayAppCommandError> {
        let directory = RelayDiagnostics.shared.journalDirectory
            .deletingLastPathComponent().appendingPathComponent("exports", isDirectory: true)
        return await withCheckedContinuation { continuation in
            programBoardOverlay.exportSupportBundle(into: directory) { result in
                continuation.resume(returning: result.mapError {
                    RelayAppCommandError("Diagnostics export failed: \($0.localizedDescription)")
                })
            }
        }
    }

    @MainActor
    func selectRelayAppProject(_ projectID: String) async -> Result<String, RelayAppCommandError> {
        guard let project = registeredProjectsV2().first(where: { $0.projectID == projectID }) else {
            return .failure(RelayAppCommandError("No registered project has id '\(projectID)'. Call list_projects for the ids."))
        }
        switch await activateProject(pathOrAlias: project.lastResolvedPath, provider: nil) {
        case .activated(_, let message): return .success(message ?? "Selected \(project.displayName).")
        case .queued(_, let message): return .success(message)
        case .failed(let message): return .failure(RelayAppCommandError(message))
        }
    }

    private var remoteSessionSnapshot: RelaySessionControlHost.Snapshot {
        let focused = activeContext.id
        let live = sessionRegistry.liveContextIDs
            .sorted { $0 == focused && $1 != focused }
            .compactMap { assistantSessionStore.document.bindings[$0]?.context }
            .map { RelaySessionControlHost.LiveSession(projectID: $0.projectID, name: $0.displayName,
                                                       agent: SessionAgent(context: $0),
                                                       ready: contextProviderReady($0.id)) }
        // RR-523: a named agent may start beside the running ones; the
        // four-agent limit refuses through newSession's message. A note in
        // progress refuses here.
        return .init(live: live, activeAgent: agentStatuses.first(where: \.isActive)?.agent,
                     launching: pendingSessionLaunchID != nil || pendingContextSelection != nil,
                     startBlockedReason: meetingNoteSnapshot.phase.ownsForeground
                        ? "Relay Runner is taking notes on this Mac. Finish the note first." : nil,
                     activity: remoteAgentActivity,
                     recordingNote: meetingNoteSnapshot.phase.isRecordingNote)
    }

    /// RR-534: a live context's provider has finished starting.
    private func contextProviderReady(_ contextID: String) -> Bool {
        guard let phase = sessionRegistry.sessions[contextID]?.phase else { return false }
        return phase != .preparing && phase != .starting
    }

    /// RR-534: the live agent whose spool has `key`.
    private func liveAgent(spoolKey key: String?) -> SessionAgent? {
        guard let key else { return nil }
        return sessionRegistry.liveContextIDs
            .first { sessionRegistry.spool(for: $0)?.key == key }
            .flatMap(SessionAgent.init(contextID:))
    }

    /// RR-534: what each agent is doing, for the phone's agent tabs. The
    /// notch glyph's status (`NotchSessionStatus.resolve`) is attributed to the
    /// agent it is about: Listening to the agent the recording goes to,
    /// Playing to the agent whose reply plays, Working to the active agent.
    /// A background agent is working while its provider turn is active.
    private var remoteAgentActivity: RelaySessionControlHost.Activity {
        var activity = RelaySessionControlHost.Activity()
        let active = agentStatuses.first(where: \.isActive)?.agent
        if pendingSessionLaunchID != nil || pendingContextSelection != nil {
            activity.launching = pendingContextSelection.map(SessionAgent.init(context:))
                ?? SessionAgent(context: activeContext)
        }
        switch NotchSessionStatus.resolve(for: stateMachine.state, hasActivityLabels: false) {
        case .listening:
            // A dictation is for the cursor, not an agent.
            guard stateMachine.state != .dictating else { break }
            let key = sttEngine.flatMap { $0.isRecording ? $0.recordingVoiceTargetSessionKey : $0.voiceTargetSessionKey }
            activity.listening = liveAgent(spoolKey: key) ?? active
        case .playing:
            activity.playing = liveAgent(spoolKey: stateMachine.speechPresentation?.sessionKey) ?? active
        case .working:
            if let active { activity.working.insert(active) }
        case .notWorking, .paused:
            break
        }
        for contextID in sessionRegistry.liveContextIDs {
            guard let agent = SessionAgent(contextID: contextID),
                  let sessionFile = sessionRegistry.spool(for: contextID)?.providerSessionID,
                  ProcessManager.providerTurnActive(forSpoolFile: sessionFile) else { continue }
            activity.working.insert(agent)
        }
        let cards = SettingsAgentPresentation.cards(
            statuses: agentStatuses, agents: config.agents, state: stateMachine.state, hasWorkingProgress: false,
            workDescriptions: agentWorkDescriptions, sessionStarts: agentSessionStarts
        )
        for card in cards where card.work?.state == SettingsAgentWorkBlock.currentState {
            activity.workingOn[card.agent] = card.work?.description
        }
        activity.orbs = AgentOrbCues.shared.remoteStatuses()
        return activity
    }

    /// RR-634: what the Agents chat reads on each refresh: every agent's
    /// state and agent-card line, exactly as the phone is told them, and the
    /// Mac's recording and reply playback attributed to the agent they are for.
    var agentChatAgentStates: AgentChatAgentStates {
        var states = AgentChatAgentStates()
        for status in RelayRemoteAgents.states(remoteSessionSnapshot, sessionReady: true, agents: config.agents) {
            guard let agent = SessionAgent(rawValue: status.agent) else { continue }
            states.activities[agent] = status.state
            if let workingOn = status.workingOn { states.workingOn[agent] = workingOn }
        }
        let active = agentStatuses.first(where: \.isActive)?.agent
        if let engine = sttEngine, engine.isRecording {
            states.voice.talking = liveAgent(spoolKey: engine.recordingVoiceTargetSessionKey) ?? active
        }
        let presentation = stateMachine.speechPresentation
        switch stateMachine.state {
        case .speaking:
            states.voice.playing = liveAgent(spoolKey: presentation?.sessionKey) ?? active
            states.voice.playingCommandSeq = presentation?.commandSequence
        case .preparing:
            states.voice.preparing = liveAgent(spoolKey: presentation?.sessionKey) ?? active
            states.voice.preparingCommandSeq = presentation?.commandSequence
        default:
            break
        }
        for (key, playback) in stateMachine.sessionPlayback {
            if let agent = liveAgent(spoolKey: key) { states.voice.playback[agent] = playback }
        }
        return states
    }

    /// RR-634: the chat's Cancel drops the message the Mac is recording for `agent`.
    func cancelChatRecording(for agent: SessionAgent) {
        guard let contextID = sessionRegistry.liveContextIDs.first(where: { SessionAgent(contextID: $0) == agent })
        else { return }
        cancelRecording(targeting: contextID)
    }

    /// RR-634: the chat's Start button starts the selected agent the way its
    /// tab does: a stopped tab starts again, resuming its conversation.
    func startChatAgent() {
        let agent = terminalPanelAgent
        if pmTabIDs.contains(activeContext.id) {
            _ = selectPMTab(activeContext.id)
        } else if !openPMTab(agent: agent) {
            _ = newSession(agent: agent)
        }
    }

    /// RR-534: the bridge asks for an agent that a phone message is addressed
    /// to. It starts as a phone `start` naming the agent and no project does:
    /// beside the running agents, or in general-tasks when none runs. The
    /// Mac's focus returns to the agent the user had chosen once it is ready,
    /// so local microphone input keeps going where it went.
    private func startAgentForRemoteMessage(_ agent: SessionAgent) {
        guard let control = remoteSessionControl, !runningAgents.contains(agent) else { return }
        let previous = sessionRegistry.liveContextIDs.contains(activeContext.id) ? activeContext.id : nil
        let reply = control.perform(.start, agent: agent)
        if let error = reply.error {
            NSLog("[AppState] Relay Remote could not start \(agent.name): \(error)")
            return
        }
        if let previous { remoteStartFocusRestore = (agent, previous) }
    }

    /// RR-649: one `session_state` push for the orb cues that changed in
    /// this pass of the run loop, however many did.
    private func scheduleOrbStatePush() {
        guard !orbStatePushScheduled else { return }
        orbStatePushScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.orbStatePushScheduled = false
            self.sessionControlServer?.pushChangedState()
        }
    }

    /// RR-534: an agent started for a phone message is ready: the phone sees
    /// it ready first, then focus returns to the agent the user had chosen.
    private func noteRemoteAgentReady(contextID: String) {
        sessionControlServer?.pushChangedState()
        guard let restore = remoteStartFocusRestore, SessionAgent(contextID: contextID) == restore.agent else { return }
        remoteStartFocusRestore = nil
        if sessionRegistry.isLive(restore.contextID), activeContext.id == contextID {
            selectPMTab(restore.contextID, showsTerminal: false)
        }
    }

    private func suspendWorkspaceForProjectPicker(_ completion: @escaping () -> Void) {
        programBoardOverlay.suspendForExternalWindowAnimated(completion: completion)
    }

    private func stopOverlay() {
        cancelPermissionSetup()

        programStatusTask?.cancel()
        programStatusTask = nil

        sttPollTimer?.invalidate()
        sttPollTimer = nil
        sttPollPass = nil
        stopNotchActivityPolling()

        overlayController?.stop()
        overlayController = nil

        perimeterOverlay?.stop()
        perimeterOverlay = nil

        Task { await eventBus?.stop() }
        eventBus = nil

        Task { await actionsBus?.stop() }
        actionsBus = nil

        sessionControlServer?.stop()
        sessionControlServer = nil

        stateMachine.reset()
        syncNotchStatusSurface()
    }

}

/// Forwards the remote gate to whichever engine is current, so a restarted
/// engine does not strand the session.
private final class AppStateRemoteGate: RemoteMicrophoneGate {
    private weak var owner: AppState?
    init(owner: AppState) { self.owner = owner }
    func suspendForRemoteDevice() { owner?.sttEngine?.suspendForRemoteDevice() }
    func resumeAfterRemoteDevice(preservingGesture: Bool) {
        owner?.sttEngine?.resumeAfterRemoteDevice(preservingGesture: preservingGesture)
    }
}

extension AppState: RelayAppCommandOwner {}
