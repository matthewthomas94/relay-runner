import Network
import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI
import UIKit

/// Owns the device key, the pairing record, the session and the voice layer.
/// The app is foreground-first (docs/specs/relay-remote.md, "Foreground and
/// background"): the channel is closed when the app leaves the foreground,
/// unless the phone is still recording or speaking under the audio background
/// mode, in which case it closes once the audio ends. It is reopened with
/// `resume_after_seq` when the app returns. RR-545: with Reply notifications on
/// and allowed, `ReplyNotifier` holds the audio session instead, the channel
/// stays open, and each reply posts a local notification. RR-568: with
/// Background playback on, it holds the session the same way and replies are
/// spoken as they would be in the app.
@MainActor
@Observable
final class AppModel {
    enum PairingState: Equatable {
        case idle
        case pairing
        case failed(String)
    }

    private(set) var deviceKey: DeviceKey?
    private(set) var paired: PairedMac?
    private(set) var session: RemoteSession?
    private(set) var voice: VoiceController?
    /// RR-558: Phonon 2 speech recognition, downloaded and prepared in the
    /// background while Apple's recognizer serves. RR-559: in memory only
    /// around speech.
    let phonon: PhononModel
    /// The Agents tab's chats, selection and per-agent state (RR-540).
    let agents: AgentsModel
    /// The Notetaker tab's open note and its conversations (RR-670).
    let notes = NotesModel()
    /// RR-671: records a note on this phone, and what it saved until each is a
    /// note on the Mac.
    let recorder: NoteRecorder
    let recordings: RecordingsModel
    /// RR-616: the Relay Ring, whose buttons talk, play and cancel.
    let ring: RingController
    /// RR-616: the Push to Talk channel a ring press records through away from the app.
    @ObservationIgnored let ringChannel = RingTalkChannel()
    private(set) var pairingState = PairingState.idle
    /// Set when the device key could not be created; pairing reports it.
    @ObservationIgnored private var keyFailure: String?
    /// The Workspace tab's selected project tab (RR-543); nil is All. Lives
    /// here so it lasts for the app session, not just while the tab is shown.
    var workspaceProject: String?
    /// RR-551: the ticket in the Workspace tab's modal. It stays set while the
    /// modal fades out, so the panel keeps its text as it leaves.
    private(set) var shownTicket: WorkspaceTicket?
    private(set) var isTicketOpen = false
    /// Where the open ticket's card was on screen, so the modal grows out of
    /// it and shrinks back into it (global coordinates).
    private(set) var ticketOrigin: CGRect?
    /// RR-545: counts the asks to show the Agents tab, as a tapped reply
    /// notification makes; the tab view switches on each change.
    private(set) var agentsTabRequests = 0
    /// RR-545: reply and lost-connection notifications in the background.
    @ObservationIgnored let notifier: ReplyNotifier
    /// Counts the asks for the open ticket's text; each one sends a `get`.
    private(set) var ticketRequests = 0
    /// The Remote mode switch (RR-454). On: this phone owns the microphone and
    /// speaker and the Mac stays quiet. Off: the Mac listens and speaks and the
    /// phone shows the text. Persisted, and sent to the Mac on connect and change.
    var remoteMode: Bool {
        didSet {
            guard remoteMode != oldValue else { return }
            remoteModePreference.isOn = remoteMode
            session?.setRemoteMode(remoteMode)
            voice?.remoteMode = remoteMode
        }
    }

    /// Auto-play or play on demand (RR-458). Persisted. Choosing Queue turns
    /// Background playback off (RR-568).
    var playbackMode: PlaybackMode {
        didSet {
            guard playbackMode != oldValue else { return }
            playbackModePreference.mode = playbackMode
            voice?.playbackMode = playbackMode
            if playbackMode == .onDemand { backgroundPlayback = false }
        }
    }

    /// RR-568: replies are spoken while the app is in the background or the
    /// phone is locked. Persisted. Turning it on sets Auto-play, which it needs.
    var backgroundPlayback: Bool {
        didSet {
            guard backgroundPlayback != oldValue else { return }
            backgroundPlaybackPreference.isOn = backgroundPlayback
            if backgroundPlayback { playbackMode = .autoPlay }
        }
    }

    /// RR-673: when this phone started recording a note; nil once it is saved
    /// or cancelled. Nothing speaks meanwhile, here or on the Mac, and nothing
    /// else takes the microphone. The recorder (RR-671) sets it, and in Debug
    /// `--recording-note`.
    var recordingStartedAt: Date? {
        didSet {
            guard recordingStartedAt != oldValue else { return }
            session?.setRecording(startedAt: recordingStartedAt)
            voice?.isRecordingNote = recordingStartedAt != nil
            voice?.syncQuiet()
            // The system's own Talk button would take the microphone too.
            if recordingStartedAt != nil { ringChannel.leave() } else { joinRingChannel() }
        }
    }

    /// The one audio session, for the voice layer and the note recorder.
    @ObservationIgnored private let audio = AudioSessionController()

    @ObservationIgnored private let secrets = KeychainStore()
    @ObservationIgnored private var pairingStore: PairingStore { PairingStore(store: secrets) }
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var bootstrapped = false
    @ObservationIgnored private var isForeground = true
    /// RR-616: the audio session is held in the background for the ring.
    @ObservationIgnored private var ringHeld = false
    @ObservationIgnored private let remoteModePreference: RemoteModePreference
    @ObservationIgnored private let playbackModePreference: PlaybackModePreference
    @ObservationIgnored private let backgroundPlaybackPreference: BackgroundPlaybackPreference

    init(remoteModePreference: RemoteModePreference = RemoteModePreference(),
         playbackModePreference: PlaybackModePreference = PlaybackModePreference(),
         backgroundPlaybackPreference: BackgroundPlaybackPreference = BackgroundPlaybackPreference(),
         agents: AgentsModel? = nil,
         notificationCenter: LocalNotificationCenter? = nil,
         phonon: PhononModel? = nil,
         ring: RingController? = nil,
         recordingStore: RecordingStore = RecordingStore(),
         noteMicrophone: NoteMicrophone? = nil) {
        var microphone = noteMicrophone
        #if DEBUG
        if LaunchOptions.current.syntheticMicrophone { microphone = SyntheticMicrophone() }
        #endif
        if let microphone {
            recorder = NoteRecorder(store: recordingStore, microphone: microphone, permission: { true })
        } else {
            recorder = NoteRecorder(store: recordingStore, microphone: PhoneMicrophone(audio: audio))
        }
        recordings = RecordingsModel(store: recordingStore)
        self.phonon = phonon ?? PhononModel()
        self.ring = ring ?? RingController()
        self.remoteModePreference = remoteModePreference
        self.playbackModePreference = playbackModePreference
        self.backgroundPlaybackPreference = backgroundPlaybackPreference
        self.agents = agents ?? AgentsModel()
        notifier = ReplyNotifier(center: notificationCenter ?? SystemNotificationCenter())
        remoteMode = remoteModePreference.isOn
        let mode = playbackModePreference.mode
        playbackMode = mode
        backgroundPlayback = backgroundPlaybackPreference.isOn && mode == .autoPlay
        notifier.holdAudio = { [weak self] on, reason in
            self?.voice?.setKeepAlive(on, for: reason) ?? false
        }
        notifier.isQuiet = { [weak self] in self?.session?.isTakingNotes ?? false }
        self.ring.onAction = { [weak self] action in self?.ringPressed(action) }
        self.ring.onConnectionChange = { [weak self] connected in
            self?.syncRingHold()
            if connected { self?.joinRingChannel() }
        }
        self.ring.onForget = { [weak self] in self?.ringChannel.leave() }
        wireRingChannel()
        wireRecorder()
    }

    private func wireRecorder() {
        recorder.beforeStart = { [weak self] in await self?.voice?.giveUpMicrophone() }
        recorder.onLevel = { [weak self] in self?.voice?.micLevel.update($0) }
        recorder.onSaved = { [weak self] in self?.recordings.add($0) }
        recorder.onChange = { [weak self] in
            guard let self else { return }
            recordingStartedAt = recorder.startedAt
            // Paused away from the app, nothing may be left keeping it awake.
            if !audio.isActive { audioBecameIdle() }
        }
        audio.onNoteInterruption = { [weak self] in self?.recorder.interrupted($0) }
    }

    /// RR-545: a tapped reply notification opens that agent's chat on the Agents tab.
    func openAgentChat(_ slug: String) {
        guard AgentsModel.slugs.contains(slug) else { return }
        agents.select(slug)
        closeTicket()
        notes.close()
        agentsTabRequests += 1
        notifier.chatOpened(slug)
    }

    /// RR-551: opens a Workspace row in the ticket modal. Text held from an
    /// earlier open is dropped, so the body loads fresh.
    func openTicket(_ row: WorkspaceTicket, from origin: CGRect? = nil) {
        ticketOrigin = origin
        session?.forgetWorkspaceTicket(projectID: row.projectId, ticketID: row.id)
        shownTicket = row
        isTicketOpen = true
        ticketRequests += 1
    }

    func closeTicket() { isTicketOpen = false }

    /// Debug only: shows a sample row in the modal without asking the Mac.
    func showSampleTicket(_ row: WorkspaceTicket, from origin: CGRect? = nil) {
        ticketOrigin = origin
        shownTicket = row
        isTicketOpen = true
    }

    /// Asks the Mac for the open ticket's text again, keeping what is shown.
    func refreshTicket() {
        guard isTicketOpen else { return }
        ticketRequests += 1
    }

    func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        do {
            deviceKey = try DeviceKeyStore.loadOrCreate(in: secrets)
        } catch {
            keyFailure = "The device key could not be created or read from the Keychain."
        }
        #if DEBUG
        let launch = LaunchOptions.current
        if launch.recordsNote { recordingStartedAt = Date() }
        if let every = launch.scriptedMacReplyEvery {
            activate(ScriptedMac.mac, transport: ScriptedMac(replyEvery: every, dropAfter: launch.scriptedMacDropAfter,
                                                             voiced: launch.scriptedMacVoiced),
                     endpoints: ScriptedMac.endpoints)
        } else if let mac = pairingStore.load() {
            activate(mac)
        }
        #else
        if let mac = pairingStore.load() { activate(mac) }
        #endif
        recordings.load()
        recorder.recover()
        Task { await notifier.refreshAuthorization() }
        // RR-557: nothing is recording at launch, whatever the control last showed.
        TalkControlState.setTalking(false)
        TalkActionInbox.shared.setHandler { [weak self] in self?.talkActionPressed() }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.session?.retryNow() }
        }
        pathMonitor.start(queue: DispatchQueue(label: "relay-remote.path"))
        // RR-558: under memory pressure in the background, Phonon goes first.
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isForeground else { return }
                self.phonon.release()
            }
        }
    }

    /// RR-616: Apple asks for the Push to Talk channel manager at launch, so
    /// the system restores the channel. Without a paired ring it is not made.
    func setUpRingChannel() {
        if ring.isPaired { ringChannel.setUp() }
    }

    /// RR-616: a launch iOS made in the background to hand back the ring's
    /// connection. The app is away until a scene becomes active, and Phonon
    /// stays out of memory as it does in the background.
    func launchedForRing() {
        LifecycleLog.note("launch: ring restoration app \(LifecycleLog.appState)")
        if UIApplication.shared.applicationState == .background { isForeground = false }
        bootstrap()
        if !isForeground { phonon.setBackground(true) }
    }

    /// RR-558: Settings › Voice › Speech Recognition.
    func setSpeechEngine(_ engine: SpeechEngine) {
        SpeechEnginePreference().engine = engine
        // Choosing Apple stops a download under way and frees the model.
        if engine == .apple { phonon.release() }
        startPhononIfChosen()
    }

    /// Downloads Phonon when it is the chosen engine. An explicit Apple
    /// choice never downloads it.
    private func startPhononIfChosen() {
        guard SpeechEnginePreference().engine == .phonon else { return }
        phonon.start()
    }

    /// RR-559: the user is about to talk (the Agents tab came up, or its
    /// composer took focus): Phonon, when chosen, loads ahead of the press.
    func speechLikely() {
        guard voice != nil, SpeechEnginePreference().engine == .phonon else { return }
        phonon.warm()
    }

    /// RR-559: whether the Agents tab, where the user talks, is on screen.
    @ObservationIgnored var isVoiceSurfaceShown = false {
        didSet { if isVoiceSurfaceShown { speechLikely() } }
    }

    // MARK: - Talk to Relay (RR-557)

    /// One press of the Action button, the Talk control or the "Talk to
    /// Relay" shortcut. The intent has already brought the app forward.
    func talkActionPressed() {
        let trigger = TriggerAgentPreference().agent
        let link = session.map { TalkAction.reachability(phase: MacSessionStatus($0).phase, sessionIdle: $0.state == .idle) }
        let context = TalkAction.Context(
            isTalking: voice?.isListening ?? false,
            isPaired: voice != nil,
            remoteMode: remoteMode,
            reachability: link ?? .reachable,
            selected: agents.selected,
            trigger: trigger,
            triggerStopped: agents.isStopped(trigger),
            triggerStarting: agents.isStarting(trigger),
            isPlaying: voice?.isSpeaking ?? false,
            talkMode: TalkModePreference().mode,
            isRecordingNote: recordingStartedAt != nil)
        switch TalkAction.decide(context) {
        case .stopAndSend:
            voice?.pressToTalkEnded()
            RelayHaptics.release()
        case .refuse(let refusal):
            // The Agents tab shows the connection message (and Get Tailscale).
            if refusal != .notPaired { openAgentChat(trigger) }
            // Its dock says "Taking notes".
            if refusal == .takingNotes { _ = voice?.admitTalk() }
            RelayHaptics.failure()
        case .start(let start):
            guard let voice else { return }
            // Always onto the Agents tab, on the trigger agent's chat.
            openAgentChat(start.agent)
            if start.stopsPlayback, let playing = agents.agent(ofSeq: voice.currentSeq), playing != start.agent {
                // Talking stops the phone and the trigger agent; this stops the one playing too.
                voice.stop(agents: [playing])
            }
            if start.startsAgent { agents.start(start.agent) }
            voice.pressToTalkBegan(agent: start.agent)
            RelayHaptics.press()
        }
    }

    // MARK: - Relay Ring (RR-616)

    /// One press of a Relay Ring button, with the haptic of the matching
    /// on-screen control. The screen follows the voice layer's state as it
    /// does for those controls.
    func ringPressed(_ action: RingAction) {
        guard let voice else {
            LifecycleLog.note("ring \(action) ignored: no Mac paired app \(LifecycleLog.appState)")
            RelayHaptics.failure()
            return
        }
        let context = RingCommand.Context(isTalking: voice.isListening,
                                          isPlaying: voice.isSpeaking || voice.isPreparing,
                                          hasWaiting: !voice.waitingSeqs.isEmpty)
        let command = RingCommand.decide(action, context)
        // RR-616: everything a press depends on, so a device check can be read from Console.
        LifecycleLog.note("ring \(action) \(command) foreground \(isForeground) app \(LifecycleLog.appState) "
                          + "remote \(remoteMode) ring hold \(ringHeld) session \(session.map { "\($0.state)" } ?? "none") "
                          + "audio \(voice.audioState)")
        switch command {
        case .startTalking:
            guard remoteMode else {
                // The Mac owns the microphone.
                RelayHaptics.failure()
                return
            }
            guard voice.admitTalk() else {
                notifier.talkRefused()
                RelayHaptics.failure()
                return
            }
            let route = RingCommand.talkRoute(away: isAway, channelJoined: ringChannel.isJoined)
            LifecycleLog.note("ring record route \(route)")
            if route == .pushToTalk {
                voice.beginSystemTalk(agent: agents.selected)
                if !ringChannel.beginTransmitting() { voice.systemTalkRefused() }
            } else {
                voice.pressToTalkBegan(agent: agents.selected)
            }
            RelayHaptics.press()
        case .sendTalking:
            voice.pressToTalkEnded()
            RelayHaptics.release()
        case .cancelTalking:
            voice.cancelTalking()
            RelayHaptics.tap()
        case .play:
            if voice.play() { RelayHaptics.tap() } else { RelayHaptics.failure() }
        case .replay:
            guard voice.replay(agent: agents.selected) else {
                RelayHaptics.failure()
                return
            }
            agents.replayRequested(for: agents.selected)
            RelayHaptics.tap()
        case .stopPlayback:
            // As the Stop control: the selected agent and the one playing.
            var targets = [agents.selected]
            if let playing = agents.agent(ofSeq: voice.currentSeq), playing != agents.selected {
                targets.append(playing)
            }
            voice.stop(agents: targets)
            RelayHaptics.tap()
        case .nothing:
            break
        }
    }

    /// Away from the app with a ring connected, holds the audio session, so a
    /// Record press can start the microphone with the phone locked, and keeps
    /// the channel to the Mac open, so the request can be sent. Released in
    /// the foreground and when the ring goes away.
    private func syncRingHold() {
        let wanted = isAway && ring.isConnected && isSessionUsable
        guard wanted != ringHeld else { return }
        if wanted {
            ringHeld = voice?.setKeepAlive(true, for: .relayRing) ?? false
            LifecycleLog.note("background: ring hold \(ringHeld) app \(LifecycleLog.appState)")
            if ringHeld { session?.start() }
        } else {
            // Cleared first, so the release that makes the audio idle closes
            // the channel unless something else keeps it.
            ringHeld = false
            voice?.setKeepAlive(false, for: .relayRing)
            LifecycleLog.note("ring hold released")
        }
    }

    /// Away from the app. A launch iOS made in the background for the ring
    /// has no scene phase change.
    private var isAway: Bool {
        !isForeground || UIApplication.shared.applicationState == .background
    }

    /// Joins the Push to Talk channel with a ring paired. Joining is allowed
    /// only in the foreground, so it is tried there; the system keeps the
    /// channel afterwards. A user who left it from the system's interface is
    /// joined again the next time the app opens.
    private func joinRingChannel() {
        guard ring.isPaired, !isAway, recordingStartedAt == nil else { return }
        ringChannel.join()
    }

    /// A transmission drives the voice layer as the ring's own presses do:
    /// its audio opens the utterance, and its end sends it.
    private func wireRingChannel() {
        ringChannel.onBegan = { [weak self] in
            // From the system's own Talk button; the ring's press already began.
            guard let self, let voice, !voice.isListening, remoteMode else { return }
            guard voice.admitTalk() else { return ringChannel.stopTransmitting() }
            voice.beginSystemTalk(agent: agents.selected)
        }
        ringChannel.onActivated = { [weak self] in self?.voice?.systemAudioActivated() }
        ringChannel.onEnded = { [weak self] in
            guard let voice = self?.voice, voice.isListening else { return }
            voice.pressToTalkEnded()
        }
        ringChannel.onDeactivated = { [weak self] in self?.voice?.systemAudioDeactivated() }
        ringChannel.onRefused = { [weak self] in self?.voice?.systemTalkRefused() }
    }

    /// Keeps the agents' state current whichever tab is on screen, so a
    /// waiting spoken message goes as soon as the Mac and its agent are ready.
    /// A session not tried yet is left alone rather than shown unreachable.
    private func observeStatus(of session: RemoteSession) {
        let status = withObservationTracking {
            MacSessionStatus(session)
        } onChange: { [weak self, weak session] in
            Task { @MainActor in
                guard let self, let session, self.session === session else { return }
                self.observeStatus(of: session)
            }
        }
        if session.state != .idle { agents.update(status) }
    }

    func pair(code: String) async {
        guard let deviceKey else {
            pairingState = .failed(keyFailure ?? "This iPhone could not create its device key.")
            return
        }
        pairingState = .pairing
        do {
            let payload = try PairingPayload.parse(code)
            let mac = try await PairingClient(transport: SSHTransport())
                .pair(payload, deviceKey: deviceKey, deviceID: UUID().uuidString.lowercased(),
                      deviceName: UIDevice.current.name)
            try Task.checkCancellation()
            try pairingStore.save(mac)
            pairingState = .idle
            activate(mac)
        } catch let failure as RemoteFailure {
            pairingState = .failed(failure.userMessage)
        } catch is CancellationError {
            pairingState = .idle
        } catch {
            pairingState = .failed("Pairing could not be saved on this iPhone.")
        }
    }

    /// Forgets the Mac on this phone. The Mac keeps its `authorized_keys`
    /// line until the device is unpaired in Relay Runner's Settings.
    func forget() {
        if ringHeld {
            ringHeld = false
            voice?.setKeepAlive(false, for: .relayRing)
        }
        // Kept, for the next Mac this phone pairs with.
        recorder.pause()
        recordings.attach(nil)
        voice?.shutdown()
        voice = nil
        session?.stop()
        session = nil
        agents.session = nil
        notes.reset()
        if let mac = paired { UserDefaults.standard.removeObject(forKey: Self.resumeKey(mac)) }
        paired = nil
        try? pairingStore.clear()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isForeground = true
            LifecycleLog.note("foreground")
            phonon.setBackground(false)
            recorder.appBecameActive()
            if voice != nil { startPhononIfChosen() }
            if isVoiceSurfaceShown { speechLikely() }
            notifier.enteredForeground(showing: agents.selected)
            syncRingHold()
            joinRingChannel()
            LifecycleLog.note("foreground: ring \(ring.phase) audio \(voice?.audioState ?? "none")")
            voice?.appBecameActive()
            Task { await notifier.refreshAuthorization() }
            // A refused host key or device key waits for "Try again".
            if let session, session.state != .failed(.hostKeyMismatch),
               session.state != .failed(.authenticationRejected) {
                session.start()
            }
        case .background:
            isForeground = false
            saveResumePoint()
            // RR-559: Phonon leaves memory now, or once an utterance still
            // recording has ended.
            phonon.setBackground(true)
            // RR-545: Reply notifications hold the audio session and keep the
            // channel open, as RR-568's Background playback does. Otherwise a
            // reply still playing, or an utterance still recording, keeps it
            // open and `audioBecameIdle` closes it afterwards.
            let speaks = backgroundPlayback && remoteMode && playbackMode == .autoPlay
            let notifying = notifier.enteredBackground(sessionUsable: isSessionUsable, backgroundPlayback: speaks)
            // RR-616: a connected ring keeps the session and the channel too.
            syncRingHold()
            let keptAlive = notifying || ringHeld
            LifecycleLog.note("background: playback \(speaks) speaking \(notifier.isSpeakingReplies) "
                              + "notifying \(notifier.isNotifying) ring \(ringHeld) audio \(voice?.isAudioActive == true)")
            LifecycleLog.note("background: ring \(ring.phase) audio \(voice?.audioState ?? "none")")
            // Auto-play waits away from the app, unless replies are spoken there.
            if !notifier.isSpeakingReplies { voice?.pauseAutoPlay() }
            if !keptAlive, voice?.isAudioActive != true {
                LifecycleLog.note("background: closing the channel")
                session?.stop()
            }
        default:
            break
        }
    }

    /// A session that can reach the Mac; a refused key waits for the user.
    private var isSessionUsable: Bool {
        guard let session, voice != nil else { return false }
        if case .failed = session.state { return false }
        return true
    }

    /// RR-645: the Mac's session wheel turns Remote mode on or off as the
    /// switch in Settings does, so the choice is kept; the session answers the
    /// Mac with `remote_mode`.
    func obeyRemoteModeRequests(from session: RemoteSession) {
        session.onRemoteModeRequest = { [weak self] enabled in self?.remoteMode = enabled }
    }

    private func activate(_ mac: PairedMac, transport: RemoteTransport = SSHTransport(),
                          endpoints: EndpointProvider? = nil) {
        guard let deviceKey else { return }
        paired = mac
        let configuration = SessionConfiguration(
            deviceID: mac.deviceID,
            deviceName: mac.deviceName,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            credentials: SSHCredentials(user: mac.user, privateKey: deviceKey.privateKey,
                                        pinnedHostKeys: Set(mac.hostKeyFingerprints)),
            resumeAfterSeq: UserDefaults.standard.object(forKey: Self.resumeKey(mac)) as? Int,
            remoteMode: remoteMode
        )
        let session = RemoteSession(configuration: configuration, transport: transport,
                                    endpoints: endpoints ?? MacEndpointResolver(mac: mac))
        session.setRecording(startedAt: recordingStartedAt)
        self.session = session
        let voice = VoiceController(session: session, phonon: phonon, audio: audio)
        voice.isRecordingNote = recordingStartedAt != nil
        voice.syncQuiet()
        voice.remoteMode = remoteMode
        voice.playbackMode = playbackMode
        voice.onAudioIdle = { [weak self] in self?.audioBecameIdle() }
        self.voice = voice
        // Each reply is filed under its agent's chat before it plays, and a
        // spoken request goes to the selected agent like a typed one.
        agents.session = session
        notes.service = .live(session)
        recordings.attach(session)
        obeyRemoteModeRequests(from: session)
        session.onInbound = { [weak self] frame in
            guard let self else { return }
            agents.receive(frame)
            if case .speech(let speech) = frame {
                notifier.receive(speech, agent: agents.owner(of: speech.agent))
            }
            self.voice?.receive(frame)
        }
        session.onStateChange = { [weak self, weak session] state in
            // A lost connection releases the hold; replies then wait for Play,
            // as they do whenever the app is away without Background playback.
            if self?.notifier.sessionStateChanged(state) == true { self?.voice?.pauseAutoPlay() }
            // RR-673: what the Mac records counts while it is connected.
            self?.voice?.syncQuiet()
            // The phone plays replies at the Mac's speech speed, so learn it on
            // every connect, not only when Settings opens.
            if state == .connected || state == .connectedToApp { _ = session?.requestSettings() }
        }
        // RR-557: a spoken request waits, shown as pending, until the Mac and
        // its agent can take it.
        voice.onSpokenRequest = { [weak self] text, agent in
            guard let self else { return }
            agents.sendSpoken(text, to: agent ?? agents.selected)
        }
        voice.onListeningChange = { [weak self] talking in
            TalkControlState.setTalking(talking)
            // RR-616: however talking ends (the ring, the screen, a lost
            // route), a Push to Talk transmission ends with it.
            if !talking { self?.ringChannel.stopTransmitting() }
        }
        // RR-603: the Workspace loads with the connection, so the tab opens on
        // its list instead of waiting for a request it sends itself.
        session.requestWorkspace()
        if isForeground { session.start() }
        observeStatus(of: session)
        startPhononIfChosen()
    }

    private func audioBecameIdle() {
        guard !isForeground, !notifier.isKeepingAlive, !ringHeld else { return }
        LifecycleLog.note("audio idle in the background: closing the channel")
        saveResumePoint()
        session?.stop()
    }

    private func saveResumePoint() {
        guard let mac = paired, let seq = session?.resumeAfterSeq else { return }
        UserDefaults.standard.set(seq, forKey: Self.resumeKey(mac))
    }

    private static func resumeKey(_ mac: PairedMac) -> String {
        "resumeAfterSeq.\(mac.deviceID)"
    }
}
