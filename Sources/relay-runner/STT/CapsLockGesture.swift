import AppKit
import CoreGraphics
import Foundation

/// Activation key gesture detection state machine.
///
/// Gesture vocabulary:
///   - Hold Control and Option: record while held, finish on release
///   - Caps Lock (or a configured key): toggle recording
///   - Whichever of the two is not the agent key dictates (RR-640): its
///     words are typed at the cursor instead of going to an agent. A legacy
///     custom key talks to agents and Control and Option dictate.
///   - Double-tap Option: play queued TTS / replay last
///   - Double-tap Control: cancel recording / dismiss TTS
///   - Double-tap Shift: toggle the routed board surface
///   - Shift-Option / Shift-Control: switch to the next / previous running agent
final class CapsLockGesture {
    typealias GlobalMonitorInstaller = (
        NSEvent.EventTypeMask,
        @escaping (NSEvent) -> Void
    ) -> Any?
    typealias LocalMonitorInstaller = (
        NSEvent.EventTypeMask,
        @escaping (NSEvent) -> NSEvent?
    ) -> Any?
    typealias MonitorRemover = (Any) -> Void
    typealias DiagnosticLogger = (String) -> Void
    /// Reads Caps Lock's on/off state. The recording toggle polls this, so it
    /// works without Accessibility and without any key event monitor. Caps
    /// Lock key events the monitors receive also count (RR-517), so a read
    /// that misses the key cannot leave the toggle dead.
    typealias CapsLockStateReader = () -> Bool
    /// Reads which modifier keys are down. Hold to talk polls this the way
    /// the Caps Lock toggle polls its state, so it needs no key monitor.
    typealias ModifierStateReader = () -> NSEvent.ModifierFlags

    /// Who a recording is for: the active agent, or dictation into the
    /// focused text field.
    enum Purpose: Equatable {
        case agent
        case dictation
    }

    /// The physical keys a recording can start from.
    enum Key: Equatable {
        case hold
        case capsLock
        case custom
    }

    enum Event: Equatable {
        case startRecording(Purpose)
        case stopRecording(text: String)
        case cancel
        /// The hold turned out to be a keyboard shortcut: drop the recording
        /// without sending it and without cancelling the agent.
        case discard
        case interrupt
        case play
        case boardToggle
        case cycleAgent(AgentCycleGesture.Direction)
    }

    /// Threshold before a held key counts as "recording" (not a tap)
    private let recordThresholdSec: Double = 0.5
    /// Maximum gap between taps in a multi-tap gesture
    private let tapWindowSec: Double = 0.6

    /// Each key's state as of the last `poll`. A recording starts only on a
    /// key's off-to-on transition while no other recording runs, so a key
    /// that changes during the other key's recording is absorbed.
    private var prevHoldOn = false
    private var prevCapsLockOn = false
    private var prevCustomOn = false
    /// The key whose press is in progress; nil while idle.
    private var activeKey: Key?
    private var recording = false
    private var transitions: [Date] = []

    /// The activation key string that selects hold to talk.
    static let holdActivationKey = "Ctrl+Alt"
    private static let holdModifiers: NSEvent.ModifierFlags = [.control, .option]
    private static let chordModifiers: NSEvent.ModifierFlags = [.control, .option, .command, .shift]
    /// The key that talks to agents and the key that dictates.
    let agentKey: Key
    let dictationKey: Key
    private let modifierState: ModifierStateReader
    /// Another key was pressed during the hold, so it is a shortcut such as
    /// Control-Option-Arrow. Ignored until both keys are released.
    private var holdBroken = false

    // Custom key support
    private let targetKeyCode: UInt16
    private let targetModifiers: NSEvent.ModifierFlags
    private let globalMonitorInstaller: GlobalMonitorInstaller
    private let localMonitorInstaller: LocalMonitorInstaller
    private let monitorRemover: MonitorRemover
    private let diagnosticLogger: DiagnosticLogger
    private let capsLockState: CapsLockStateReader
    private var customKeyDown = false
    private var keyMonitors: [Any] = []
    private var modifierGlobalMonitor: Any?
    private var customKeyGlobalMonitor: Any?
    private var globalMonitorRetryWorkItem: DispatchWorkItem?
    private var loggedGlobalMonitorFailure = false
    private var stoppingMonitors = false
    private var monitorGeneration = 0
    /// Caps Lock `flagsChanged` events seen by the monitors. Counted, never
    /// logged per event, so a silent Caps Lock can be told from a missing one.
    private(set) var capsLockKeyEventCount = 0
    /// Caps Lock's state from whichever source changed most recently: the
    /// state read or a `flagsChanged` event (every modifier event carries it).
    /// A read that misses the key can't leave the toggle dead, and an off
    /// event missed while no global monitor is attached can't leave it stuck
    /// on, because the read's own transition then wins.
    private var latestCapsLockOn = false
    /// The state read's last value, so only its transitions override events.
    private var lastReadCapsLockOn = false
    static let capsLockKeyCode: UInt16 = 57

    // Menu-driven activation override (nil = use hardware state)
    private var manualKeyDown: Bool?

    // Modifier double-tap tracking
    private var optionTaps: [Date] = []
    private var optionWasDown = false
    private var controlTaps: [Date] = []
    private var controlWasDown = false
    private var pendingPlay = false
    private var pendingCancel = false
    private var pendingBoardToggle = false
    private var boardHotkeyGesture = BoardHotkeyGesture()
    private var agentCycleGesture = AgentCycleGesture()
    private var pendingAgentCycle: AgentCycleGesture.Direction?

    /// Modal confirmation gate. When `stateMachine?.pendingConfirmation != nil`
    /// the modifier double-taps mean yes/no instead of play/cancel:
    ///   Option ×2 → confirmationResolver(true)
    ///   Control ×2 → confirmationResolver(false)
    /// When no confirmation is pending, gestures behave as before (play / cancel).
    /// Wired up in AppState.startOverlay() so the gesture object stays
    /// independent of the cross-process IPC layer.
    weak var stateMachine: StateMachine?
    var confirmationResolver: ((Bool) -> Void)?

    init(
        activationKey: String = "",
        globalMonitorInstaller: @escaping GlobalMonitorInstaller = { mask, handler in
            NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler)
        },
        localMonitorInstaller: @escaping LocalMonitorInstaller = { mask, handler in
            NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
        },
        monitorRemover: @escaping MonitorRemover = { monitor in
            NSEvent.removeMonitor(monitor)
        },
        diagnosticLogger: @escaping DiagnosticLogger = RelayUnifiedLog.sink(category: "CapsLockGesture"),
        capsLockState: @escaping CapsLockStateReader = CapsLockGesture.isCapsLockOn,
        modifierState: @escaping ModifierStateReader = CapsLockGesture.modifiersDown
    ) {
        self.modifierState = modifierState
        let isCapsLock = activationKey.isEmpty
            || activationKey.lowercased() == "caps lock"
            || activationKey.lowercased() == "capslock"
        if activationKey == Self.holdActivationKey {
            agentKey = .hold
            dictationKey = .capsLock
            targetKeyCode = 0
            targetModifiers = []
        } else if isCapsLock {
            agentKey = .capsLock
            dictationKey = .hold
            targetKeyCode = 0
            targetModifiers = []
        } else {
            agentKey = .custom
            dictationKey = .hold
            let (code, mods) = Self.parseKeyString(activationKey)
            targetKeyCode = code ?? 0
            targetModifiers = mods
        }

        self.globalMonitorInstaller = globalMonitorInstaller
        self.localMonitorInstaller = localMonitorInstaller
        self.monitorRemover = monitorRemover
        self.diagnosticLogger = diagnosticLogger
        self.capsLockState = capsLockState
        lastReadCapsLockOn = capsLockState()
        latestCapsLockOn = lastReadCapsLockOn
        prevCapsLockOn = watchesCapsLock ? latestCapsLockOn : false

        startModifierMonitor()
        if usesCustomKey {
            startKeyMonitor()
        }
        diagnosticLogger(
            "[CapsLockGesture] armed key=\(Self.name(agentKey)) " +
            "monitors=\(keyMonitors.count) global=\(modifierGlobalMonitor != nil) " +
            "dictation=\(Self.name(dictationKey))"
        )
    }

    static func isCapsLockOn() -> Bool {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        return flags.contains(.maskAlphaShift)
    }

    static func modifiersDown() -> NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(CGEventSource.flagsState(.combinedSessionState).rawValue))
    }

    /// Control and Option are held, with neither Command nor Shift.
    static func isHoldChord(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection(chordModifiers) == holdModifiers
    }

    private static func name(_ key: Key) -> String {
        switch key {
        case .hold: return "hold"
        case .capsLock: return "caps-lock"
        case .custom: return "custom"
        }
    }

    private var usesCustomKey: Bool { agentKey == .custom }
    private var watchesCapsLock: Bool { agentKey == .capsLock || dictationKey == .capsLock }

    func purpose(of key: Key) -> Purpose { key == agentKey ? .agent : .dictation }

    /// A key's state, with the menu override applied to the agent key.
    private func isOn(_ key: Key) -> Bool {
        if key == agentKey, let manual = manualKeyDown { return manual }
        return hardwareOn(key)
    }

    /// A key's own state, ignoring the menu override.
    private func hardwareOn(_ key: Key) -> Bool {
        switch key {
        case .hold: return !holdBroken && Self.isHoldChord(modifierState())
        case .capsLock: return capsLockOn
        case .custom: return customKeyDown
        }
    }

    private func previous(_ key: Key) -> Bool {
        switch key {
        case .hold: return prevHoldOn
        case .capsLock: return prevCapsLockOn
        case .custom: return prevCustomOn
        }
    }

    private func setPrevious(_ key: Key, _ on: Bool) {
        switch key {
        case .hold: prevHoldOn = on
        case .capsLock: prevCapsLockOn = on
        case .custom: prevCustomOn = on
        }
    }

    /// Caps Lock's state by the most recent transition of the state read or
    /// a key event.
    private var capsLockOn: Bool {
        let read = capsLockState()
        if read != lastReadCapsLockOn {
            lastReadCapsLockOn = read
            latestCapsLockOn = read
        }
        return latestCapsLockOn
    }

    /// The global key monitor is installed, so keys pressed while another
    /// app is in front reach the gesture. False until macOS lets it attach;
    /// the gesture retries every second.
    var hasGlobalKeyMonitor: Bool { hasAllGlobalMonitors }

    /// Toggle recording from the menu button.
    func toggleActivation() {
        if manualKeyDown != nil {
            manualKeyDown = nil
        } else {
            manualKeyDown = !hardwareOn(agentKey)
        }
    }

    /// Takes a pending double-Shift Workspace toggle without polling anything
    /// else, for while a remote device (Relay Remote) holds the microphone and
    /// recording gestures are ignored.
    func takeBoardToggle() -> Bool {
        guard pendingBoardToggle else { return false }
        pendingBoardToggle = false
        return true
    }

    /// Takes a pending Shift-Option or Shift-Control agent switch the same way,
    /// so switching agents still works while Relay Remote holds the microphone.
    func takeAgentCycle() -> AgentCycleGesture.Direction? {
        defer { pendingAgentCycle = nil }
        return pendingAgentCycle
    }

    /// Takes a pending double-tap Control the same way, for while a sent
    /// recording is still being read and new recordings have to wait.
    func takeCancel() -> Bool {
        defer { pendingCancel = false }
        return pendingCancel
    }

    /// Drops modifier shortcuts (play, cancel, Workspace, agent switch) pressed
    /// while Relay Remote held the mic, so none replays when the Mac takes it back.
    func clearPendingGestures() {
        clearModifierTaps()
    }

    /// Poll the activation key state and return any gesture event detected.
    /// Call this at ~50ms intervals.
    func poll(currentSegment: String) -> Event? {
        // Check modifier double-tap events first
        if pendingCancel {
            pendingCancel = false
            return .cancel
        }
        if pendingPlay {
            pendingPlay = false
            return .play
        }
        if pendingBoardToggle {
            pendingBoardToggle = false
            return .boardToggle
        }
        if let direction = pendingAgentCycle {
            pendingAgentCycle = nil
            return .cycleAgent(direction)
        }

        if holdBroken {
            let holdActive = activeKey == .hold && !(agentKey == .hold && manualKeyDown != nil)
            if !Self.isHoldChord(modifierState()) { holdBroken = false }
            if holdActive {
                recording = false
                transitions.removeAll()
                activeKey = nil
                prevHoldOn = false
                return .discard
            }
        }

        let agentOn = isOn(agentKey)
        let dictationOn = isOn(dictationKey)

        guard let active = activeKey else {
            // Idle: the first key to go down starts a recording for its purpose.
            defer {
                setPrevious(agentKey, agentOn)
                setPrevious(dictationKey, dictationOn)
            }
            if agentOn && !previous(agentKey) {
                activeKey = agentKey
                return .startRecording(.agent)
            }
            if dictationOn && !previous(dictationKey) {
                activeKey = dictationKey
                return .startRecording(.dictation)
            }
            return nil
        }

        // One recording at a time: the other key's changes are absorbed.
        let other = active == agentKey ? dictationKey : agentKey
        setPrevious(other, other == agentKey ? agentOn : dictationOn)
        let keyOn = active == agentKey ? agentOn : dictationOn
        setPrevious(active, keyOn)

        if !keyOn {
            activeKey = nil
            // Key released while recording: finish it.
            if recording {
                recording = false
                transitions.removeAll()
                if !currentSegment.isEmpty {
                    return .stopRecording(text: currentSegment)
                } else {
                    return .interrupt
                }
            }
            return nil
        }

        // Enter recording mode once held past tap threshold
        if !recording {
            if transitions.isEmpty {
                transitions = [Date()]
            }
            if let first = transitions.first, Date().timeIntervalSince(first) >= recordThresholdSec {
                recording = true
                transitions.removeAll()
            }
        }

        return nil
    }

    var isRecording: Bool { recording }

    /// Who the press in progress is for; nil while idle.
    var recordingPurpose: Purpose? { activeKey.map(purpose(of:)) }

    /// A recording key is down as of the last `poll`, before or after the
    /// recording threshold. False once released or after an external reset.
    var isActivationHeld: Bool { activeKey != nil }

    /// The agent key was pressed and no `poll` has consumed it yet.
    var activationPending: Bool { activeKey == nil && isOn(agentKey) && !previous(agentKey) }

    /// RR-674: ends the press in progress as releasing its key would, so what
    /// was said is finished. The key itself starts nothing until pressed again.
    func finishPress(currentSegment: String) -> Event? {
        let finishes = recording
        reset()
        guard finishes else { return nil }
        return currentSegment.isEmpty ? .interrupt : .stopRecording(text: currentSegment)
    }

    /// Ends any press in progress. A key still held, or a Caps Lock left on,
    /// starts nothing until it is released and pressed again.
    func reset() {
        recording = false
        transitions.removeAll()
        manualKeyDown = nil
        activeKey = nil
        setPrevious(agentKey, isOn(agentKey))
        setPrevious(dictationKey, isOn(dictationKey))
    }

    // MARK: - Modifier double-tap monitoring (Option = play, Control = cancel)

    private func startModifierMonitor() {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        installModifierGlobalMonitor()

        let local = localMonitorInstaller(mask) { [weak self] event in
            self?.handleModifierMonitorEvent(event)
            return event
        }
        if let local {
            keyMonitors.append(local)
            logMonitorActive("modifier-local")
        }
        updateGlobalMonitorRetry()
    }

    private func installModifierGlobalMonitor() {
        guard modifierGlobalMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        guard let monitor = globalMonitorInstaller(mask, { [weak self] event in
            self?.handleModifierMonitorEvent(event)
        }) else { return }
        modifierGlobalMonitor = monitor
        keyMonitors.append(monitor)
        logMonitorActive("modifier-global")
    }

    private func handleModifierMonitorEvent(_ event: NSEvent) {
        guard !stoppingMonitors else { return }
        switch event.type {
        case .flagsChanged:
            if watchesCapsLock {
                latestCapsLockOn = event.modifierFlags.contains(.capsLock)
                // Read transitions count from here, so a later change the
                // read sees still wins over this event.
                lastReadCapsLockOn = capsLockState()
            }
            if event.keyCode == Self.capsLockKeyCode {
                capsLockKeyEventCount += 1
                if capsLockKeyEventCount == 1 {
                    diagnosticLogger("[CapsLockGesture] first Caps Lock key event seen")
                }
            }
            handleModifierEvent(event)
        case .keyDown:
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.option) {
                optionTaps.removeAll()
                pendingPlay = false
            }
            if flags.contains(.control) {
                controlTaps.removeAll()
                pendingCancel = false
            }
            if Self.isHoldChord(flags) {
                holdBroken = true
            }
            boardHotkeyGesture.handleKeyDown()
            agentCycleGesture.handleKeyDown()
        default:
            break
        }
    }

    private func handleModifierEvent(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let now = Date()

        // Option key double-tap → play (or "yes" while a confirmation is pending)
        let optionDown = flags.contains(.option)
        if optionDown && !optionWasDown {
            optionTaps.append(now)
            optionTaps = optionTaps.filter { now.timeIntervalSince($0) < tapWindowSec }
            if optionTaps.count >= 2 {
                optionTaps.removeAll()
                if stateMachine?.pendingConfirmation != nil, let resolver = confirmationResolver {
                    resolver(true)
                } else {
                    pendingPlay = true
                }
            }
        }
        optionWasDown = optionDown

        // Control key double-tap → cancel (or "no" while a confirmation is pending)
        let controlDown = flags.contains(.control)
        if controlDown && !controlWasDown {
            controlTaps.append(now)
            controlTaps = controlTaps.filter { now.timeIntervalSince($0) < tapWindowSec }
            if controlTaps.count >= 2 {
                controlTaps.removeAll()
                if stateMachine?.pendingConfirmation != nil, let resolver = confirmationResolver {
                    resolver(false)
                } else {
                    pendingCancel = true
                }
            }
        }
        controlWasDown = controlDown

        // Pressing the two keys to talk or dictate is not a tap of either one.
        if optionDown, controlDown {
            optionTaps.removeAll()
            controlTaps.removeAll()
            pendingPlay = false
            pendingCancel = false
        }

        if boardHotkeyGesture.handleFlagsChanged(event.modifierFlags, at: now) {
            pendingBoardToggle = true
        }

        // Shift-Option and Shift-Control switch agents; their Option or
        // Control press is not a tap toward play or cancel.
        if let direction = agentCycleGesture.handleFlagsChanged(event.modifierFlags) {
            pendingAgentCycle = direction
        }
        if agentCycleGesture.isChordHeld {
            optionTaps.removeAll()
            controlTaps.removeAll()
            pendingPlay = false
            pendingCancel = false
        }
    }

    // MARK: - Custom key monitoring

    private func startKeyMonitor() {
        let mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged]
        installCustomKeyGlobalMonitor()

        let local = localMonitorInstaller(mask) { [weak self] event in
            self?.handleKeyEvent(event)
            return event
        }
        if let local {
            keyMonitors.append(local)
            logMonitorActive("custom-key-local")
        }
        updateGlobalMonitorRetry()
    }

    private func installCustomKeyGlobalMonitor() {
        guard customKeyGlobalMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged]
        guard let monitor = globalMonitorInstaller(mask, { [weak self] event in
            self?.handleKeyEvent(event)
        }) else { return }
        customKeyGlobalMonitor = monitor
        keyMonitors.append(monitor)
        logMonitorActive("custom-key-global")
    }

    func retryMissingGlobalMonitors() {
        guard !stoppingMonitors else { return }
        installModifierGlobalMonitor()
        if usesCustomKey {
            installCustomKeyGlobalMonitor()
        }
        updateGlobalMonitorRetry()
    }

    private var hasAllGlobalMonitors: Bool {
        modifierGlobalMonitor != nil
            && (!usesCustomKey || customKeyGlobalMonitor != nil)
    }

    private func updateGlobalMonitorRetry() {
        if hasAllGlobalMonitors {
            globalMonitorRetryWorkItem?.cancel()
            globalMonitorRetryWorkItem = nil
            if loggedGlobalMonitorFailure {
                diagnosticLogger("[CapsLockGesture] global monitor recovered")
                loggedGlobalMonitorFailure = false
                // A monitor that attaches late starts from a clean slate, so
                // taps half-seen before it can't complete a double tap.
                clearModifierTaps()
            }
            return
        }

        if !loggedGlobalMonitorFailure {
            diagnosticLogger("[CapsLockGesture] global monitor unavailable; retrying")
            loggedGlobalMonitorFailure = true
        }
        guard globalMonitorRetryWorkItem == nil else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.globalMonitorRetryWorkItem = nil
            self.retryMissingGlobalMonitors()
        }
        globalMonitorRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: workItem)
    }

    private func clearModifierTaps() {
        optionTaps.removeAll()
        controlTaps.removeAll()
        pendingPlay = false
        pendingCancel = false
        pendingBoardToggle = false
        boardHotkeyGesture = BoardHotkeyGesture()
        agentCycleGesture = AgentCycleGesture()
        pendingAgentCycle = nil
    }

    private func handleKeyEvent(_ event: NSEvent) {
        guard !stoppingMonitors else { return }
        manualKeyDown = nil

        if event.type == .flagsChanged {
            guard event.keyCode == targetKeyCode else { return }
            customKeyDown = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(targetModifiers)
            return
        }

        guard event.keyCode == targetKeyCode else { return }

        if !targetModifiers.isEmpty {
            let current = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard current == targetModifiers else {
                customKeyDown = false
                return
            }
        }

        if event.type == .keyDown && !event.isARepeat {
            customKeyDown.toggle()
        }
    }

    func stopMonitoring() {
        stopKeyMonitor()
    }

    private func stopKeyMonitor() {
        guard !stoppingMonitors else { return }
        stoppingMonitors = true
        globalMonitorRetryWorkItem?.cancel()
        globalMonitorRetryWorkItem = nil
        let monitorCount = keyMonitors.count
        for monitor in keyMonitors {
            monitorRemover(monitor)
        }
        keyMonitors.removeAll()
        modifierGlobalMonitor = nil
        customKeyGlobalMonitor = nil
        latestCapsLockOn = lastReadCapsLockOn
        diagnosticLogger("[CapsLockGesture] monitors stopped count=\(monitorCount)")
    }

    private func logMonitorActive(_ identity: String) {
        monitorGeneration += 1
        diagnosticLogger(
            "[CapsLockGesture] monitor active identity=\(identity) generation=\(monitorGeneration)"
        )
    }

    // MARK: - Key string parsing

    static func parseKeyString(_ keyString: String) -> (UInt16?, NSEvent.ModifierFlags) {
        let parts = keyString.split(separator: "+").map(String.init)
        guard let keyName = parts.last else { return (nil, []) }

        var modifiers: NSEvent.ModifierFlags = []
        for part in parts.dropLast() {
            switch part {
            case "Ctrl":  modifiers.insert(.control)
            case "Alt":   modifiers.insert(.option)
            case "Shift": modifiers.insert(.shift)
            case "Cmd":   modifiers.insert(.command)
            default: break
            }
        }

        let code = keyCodeFor(keyName)
        return (code, modifiers)
    }

    private static func keyCodeFor(_ name: String) -> UInt16? {
        switch name {
        case "F1":     return 122
        case "F2":     return 120
        case "F3":     return 99
        case "F4":     return 118
        case "F5":     return 96
        case "F6":     return 97
        case "F7":     return 98
        case "F8":     return 100
        case "F9":     return 101
        case "F10":    return 109
        case "F11":    return 103
        case "F12":    return 111
        case "Return": return 36
        case "Tab":    return 48
        case "Space":  return 49
        default:
            if name.count == 1, let char = name.lowercased().first {
                let charMap: [Character: UInt16] = [
                    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
                    "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
                    "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
                    "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32,
                    "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
                ]
                return charMap[char]
            }
            return nil
        }
    }

    deinit {
        stopKeyMonitor()
    }
}
