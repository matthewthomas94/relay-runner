import AppKit
import CryptoKit
import Darwin
import Observation
import SwiftTerm
import SwiftUI
import UserNotifications

struct InboxRecoveryBlocker: Codable, Equatable {
    let intent_id: String
    let command_seq: Int
    let command_id: String
    let recovered_at: Double
}

protocol EmbeddedTerminalProcess: AnyObject {
    var view: NSView { get }
    var isRunning: Bool { get }
    var hasFocus: Bool { get }
    var childPID: Int? { get }
    var hasUnsubmittedInput: Bool { get }
    /// When the person last typed into the PTY (RR-473 idle clock).
    var lastUserInputAt: Date? { get }
    /// RR-556: what the chat reads to tell when only the terminal can answer.
    var terminalSignals: EmbeddedTerminalSignals { get }
    /// RR-636: the provider whose screens the terminal shows.
    var promptStyle: RelayPromptLayout.Style? { get }
    /// RR-636: the provider's screen, for the chat's prompt cards; nil when
    /// it cannot be read now.
    func readPromptScreen() -> AgentPromptScreen?
    /// RR-636: keys that answer a prompt; false when they cannot be sent now.
    func sendPromptKeys(_ keys: [UInt8]) -> Bool
    /// The chat closed a question with Escape, which ends the provider's turn.
    func noteQuestionSkipped()
    var onExit: ((Int32?) -> Void)? { get set }
    var onReady: (() -> Void)? { get set }
    /// The provider's interface has taken the terminal and may need the
    /// person. Claude reaches this before readiness when it opens first-run
    /// screens such as folder trust.
    var onInteractive: (() -> Void)? { get set }
    var onTitle: ((String) -> Void)? { get set }
    /// The provider finished a turn, rang the bell or posted a notification.
    var onAttention: (() -> Void)? { get set }
    var onDeliveryBlocked: ((Bool) -> Void)? { get set }
    var onInboxRecoveryBlocked: ((InboxRecoveryBlocker?) -> Void)? { get set }
    func submitContextContinuation(_ continuation: AssistantSessionStore.Continuation) -> Bool
    func cancelContextContinuation(id: String)
    func requestDeliveryRecovery() -> Bool
    func skipUncertainMessage(_ blocker: InboxRecoveryBlocker) -> Bool

    func start(_ launch: ProcessManager.PreparedSessionLaunch) throws
    func focus()
    func terminate()
}

extension EmbeddedTerminalProcess {
    func submitContextContinuation(_ continuation: AssistantSessionStore.Continuation) -> Bool { false }
    func cancelContextContinuation(id: String) {}
    var hasUnsubmittedInput: Bool { false }
    var lastUserInputAt: Date? { nil }
    var terminalSignals: EmbeddedTerminalSignals { EmbeddedTerminalSignals() }
    var promptStyle: RelayPromptLayout.Style? { nil }
    func readPromptScreen() -> AgentPromptScreen? { nil }
    func sendPromptKeys(_ keys: [UInt8]) -> Bool { false }
    func noteQuestionSkipped() {}
    var onAttention: (() -> Void)? { get { nil } set {} }
}

/// RR-556: the terminal's own evidence of what its provider is showing, from
/// the prompt reader that Shift-arrow selection uses and the PTY's output clock.
struct EmbeddedTerminalSignals: Equatable {
    /// Whether the provider's prompt box is on screen at the cursor; nil when
    /// the terminal cannot tell.
    var promptOnScreen: Bool?
    /// When the provider last wrote to the terminal.
    var lastOutputAt: Date?
}

enum EmbeddedTerminalProcessError: LocalizedError, Equatable {
    case alreadyRunning
    case couldNotStart

    var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            return "A Relay Runner session is already active."
        case .couldNotStart:
            return "The embedded terminal could not start the agent process."
        }
    }
}

/// Long-lived owner for the terminal process. Workspace views only borrow the
/// hosted NSView, so hiding the overlay or switching tabs cannot end a session.
@Observable
final class EmbeddedTerminalSession {
    enum Phase: Equatable {
        case idle
        case preparing
        case starting
        case running
        case external
        case ended
        case exited(Int32?)
        case failed(String)

        var isActive: Bool {
            switch self {
            case .preparing, .starting, .running, .external: return true
            case .idle, .ended, .exited, .failed: return false
            }
        }
    }

    typealias ProcessFactory = () -> EmbeddedTerminalProcess

    private(set) var phase: Phase = .idle
    private(set) var providerName = "Agent"
    private(set) var workingDirectory = FileManager.default.homeDirectoryForCurrentUser.path
    private(set) var terminalTitle = ""
    private(set) var presentationRevision = 0
    private(set) var deliveryBlocked = false
    private(set) var inboxRecoveryBlocker: InboxRecoveryBlocker?
    private(set) var providerInterfaceShown = false
    /// The provider itself started, then exited before interactive readiness.
    private(set) var providerExitedBeforeReadiness = false
    /// What the latest start has reached; meaningful only while it is under way.
    private(set) var startStep: AgentStartStep?
    @ObservationIgnored private var startStepTimer: Timer?
    var deliveryRecoveryMessage: String?

    @ObservationIgnored private let processFactory: ProcessFactory
    @ObservationIgnored private var process: EmbeddedTerminalProcess?
    @ObservationIgnored private var exitHandler: ((Int32?) -> Void)?
    @ObservationIgnored private var readyHandler: (() -> Void)?
    @ObservationIgnored private var attentionHandler: (() -> Void)?
    @ObservationIgnored private var diagnostics: EmbeddedAgentDiagnostics?
    @ObservationIgnored private var providerKey: String?
    @ObservationIgnored private var supportCorrelationID: String?

    init(processFactory: @escaping ProcessFactory = { SwiftTermEmbeddedProcess() }) {
        self.processFactory = processFactory
    }

    var hostedView: NSView? { process?.view }
    var hasTerminalFocus: Bool { process?.hasFocus == true }
    var isEmbeddedProcessRunning: Bool {
        (phase == .starting || phase == .running) && process?.isRunning == true
    }
    /// Unlike `isEmbeddedProcessRunning`, this remains true after `end()` has
    /// requested termination but before the child actually releases its PTY.
    var hasLiveEmbeddedProcess: Bool { process?.isRunning == true }
    var hasUnsubmittedInput: Bool { process?.hasUnsubmittedInput == true }
    var lastUserInputAt: Date? { process?.lastUserInputAt }
    var terminalSignals: EmbeddedTerminalSignals { process?.terminalSignals ?? EmbeddedTerminalSignals() }
    /// RR-636: the provider whose screens the terminal shows.
    var promptStyle: RelayPromptLayout.Style? { process?.promptStyle }
    /// RR-636: the provider's screen, read only while it runs.
    func readPromptScreen() -> AgentPromptScreen? {
        phase == .running ? process?.readPromptScreen() : nil
    }
    /// RR-636: keys that answer a prompt, only while the provider runs.
    func sendPromptKeys(_ keys: [UInt8]) -> Bool {
        phase == .running && process?.sendPromptKeys(keys) == true
    }
    func noteQuestionSkipped() { process?.noteQuestionSkipped() }
    /// RR-473: surfaces a provider that never wrote its transcript.
    func observeTranscript(expectedPath: String?, activityObserved: Bool) {
        let exists = expectedPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
        diagnostics?.recordTranscriptMissingIfNeeded(
            expectedPath: expectedPath, exists: exists, activityObserved: activityObserved)
    }
    func submitContextContinuation(_ continuation: AssistantSessionStore.Continuation) -> Bool {
        guard phase == .running, !deliveryBlocked, inboxRecoveryBlocker == nil else { return false }
        return process?.submitContextContinuation(continuation) == true
    }
    func cancelContextContinuation(id: String) { process?.cancelContextContinuation(id: id) }
    var diagnosticEventPath: String? { diagnostics?.eventsURL.path }
    /// Whether the tab shows the terminal. Once a session has ended or exited
    /// the tab returns to its empty state, even while the PTY is torn down; a
    /// failure keeps its output on screen.
    var presentsTerminal: Bool {
        guard hostedView != nil else { return false }
        switch phase {
        case .ended, .exited: return false
        default: return true
        }
    }

    /// What the loader says while it stands in for the terminal: while the
    /// provider is updated, then until its interface is on screen.
    var loadingStatus: String? {
        switch phase {
        case .preparing:
            return "Updating \(providerName)"
        case .starting where !providerInterfaceShown:
            return "Starting \(providerName)"
        default:
            return nil
        }
    }

    func setExitHandler(_ handler: @escaping (Int32?) -> Void) {
        exitHandler = handler
    }

    func setReadyHandler(_ handler: @escaping () -> Void) {
        readyHandler = handler
    }

    func setAttentionHandler(_ handler: @escaping () -> Void) {
        attentionHandler = handler
    }

    func beginPreparing(
        providerName: String,
        providerKey: String? = nil,
        workingDirectory: String,
        recordDiagnostics: Bool = false
    ) throws {
        guard !phase.isActive, !hasLiveEmbeddedProcess else { throw EmbeddedTerminalProcessError.alreadyRunning }
        self.providerName = providerName
        self.providerKey = providerKey
        self.workingDirectory = workingDirectory
        terminalTitle = ""
        deliveryBlocked = false
        inboxRecoveryBlocker = nil
        deliveryRecoveryMessage = nil
        diagnostics = recordDiagnostics
            ? EmbeddedAgentDiagnostics.start(
                provider: providerKey ?? providerName.lowercased(),
                workingDirectory: workingDirectory
            )
            : nil
        phase = .preparing
        startStep = .updating
    }

    /// Follows the launcher's events until the session is ready or has failed.
    /// They come from the launcher's shell as well as this process, into one
    /// small file, so it is read rather than observed.
    private func followStartStep() {
        startStepTimer?.invalidate()
        startStep = .tools
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self, self.phase == .starting else {
                timer.invalidate()
                return
            }
            guard let path = self.diagnosticEventPath,
                  let events = try? String(contentsOfFile: path, encoding: .utf8),
                  let step = AgentStartStep(events: events), step != self.startStep else { return }
            self.startStep = step
        }
        RunLoop.main.add(timer, forMode: .common)
        startStepTimer = timer
    }

    func start(_ launch: ProcessManager.PreparedSessionLaunch) throws {
        guard phase == .preparing else { throw EmbeddedTerminalProcessError.alreadyRunning }
        supportCorrelationID = launch.diagnosticsCorrelationID
        RelayDiagnostics.shared.record(
            process: "provider",
            phase: "provider_readiness",
            outcome: "started",
            correlationID: launch.diagnosticsCorrelationID,
            provider: providerKey
        )

        let next = processFactory()
        next.onInboxRecoveryBlocked = { [weak self, weak next] blocker in
            DispatchQueue.main.async {
                guard let self, let next, self.process === next,
                      self.phase == .running || self.phase == .starting else { return }
                self.inboxRecoveryBlocker = blocker
                self.deliveryRecoveryMessage = nil
            }
        }
        next.onDeliveryBlocked = { [weak self, weak next] blocked in
            DispatchQueue.main.async {
                guard let self, let next, self.process === next,
                      self.phase == .running || self.phase == .starting else { return }
                self.deliveryBlocked = blocked
            }
        }
        next.onTitle = { [weak self, weak next] title in
            guard let self, let next, self.process === next else { return }
            self.terminalTitle = title
        }
        next.onAttention = { [weak self, weak next] in
            DispatchQueue.main.async {
                guard let self, let next, self.process === next else { return }
                self.attentionHandler?()
            }
        }
        next.onInteractive = { [weak self, weak next] in
            let applyInteractive = { [weak self, weak next] in
                guard let self,
                      let next,
                      self.process === next,
                      self.phase == .starting else { return }
                self.providerInterfaceShown = true
            }
            if Thread.isMainThread {
                applyInteractive()
            } else {
                DispatchQueue.main.async(execute: applyInteractive)
            }
        }
        next.onReady = { [weak self, weak next] in
            let applyReady = { [weak self, weak next] in
                guard let self,
                      let next,
                      self.process === next,
                      self.phase == .starting else { return }
                self.diagnostics?.markInteractiveReady()
                self.phase = .running
                RelayDiagnostics.shared.record(
                    process: "provider",
                    phase: "provider_readiness",
                    outcome: "ready",
                    correlationID: self.supportCorrelationID ?? launch.diagnosticsCorrelationID,
                    provider: self.providerKey
                )
                self.readyHandler?()
            }
            if Thread.isMainThread {
                applyReady()
            } else {
                DispatchQueue.main.async(execute: applyReady)
            }
        }
        next.onExit = { [weak self, weak next] rawStatus in
            guard let self, let next else { return }
            DispatchQueue.main.async { [weak self, weak next] in
                guard let self,
                      let next,
                      self.process === next else { return }
                let exitedBeforeReadiness = self.phase == .starting
                guard exitedBeforeReadiness || self.phase == .running else { return }
                let exitCode = Self.decodeWaitStatus(rawStatus)
                let providerSpawned = self.diagnostics.map {
                    $0.recordedOutcome(for: "provider_spawn") != nil
                } ?? true
                if exitedBeforeReadiness && !providerSpawned {
                    let bridgeOutcome = self.diagnostics?.recordedOutcome(
                        for: "bridge_socket_readiness"
                    )
                    self.diagnostics?.markLaunchFailed(rawStatus: rawStatus)
                    self.phase = .failed(Self.launchFailureMessage(
                        providerName: self.providerName,
                        rawStatus: rawStatus,
                        bridgeSocketOutcome: bridgeOutcome
                    ))
                    RelayDiagnostics.shared.record(
                        process: "provider",
                        phase: "provider_readiness",
                        outcome: "failed",
                        correlationID: self.supportCorrelationID ?? launch.diagnosticsCorrelationID,
                        provider: self.providerKey,
                        summary: "launcher exited before provider spawn",
                        attributes: ["exit_code": exitCode.map(String.init) ?? "unknown"]
                    )
                } else if exitedBeforeReadiness {
                    self.providerExitedBeforeReadiness = true
                    self.diagnostics?.markExited(
                        rawStatus: rawStatus,
                        beforeInteractiveReadiness: true
                    )
                    self.phase = .failed(Self.earlyExitMessage(
                        providerName: self.providerName,
                        rawStatus: rawStatus
                    ))
                    RelayDiagnostics.shared.record(
                        process: "provider",
                        phase: "provider_readiness",
                        outcome: "failed",
                        correlationID: self.supportCorrelationID ?? launch.diagnosticsCorrelationID,
                        provider: self.providerKey,
                        summary: "provider exited before interactive readiness",
                        attributes: ["exit_code": exitCode.map(String.init) ?? "unknown"]
                    )
                } else {
                    self.diagnostics?.markExited(
                        rawStatus: rawStatus,
                        beforeInteractiveReadiness: false
                    )
                    self.phase = .exited(exitCode)
                }
                self.exitHandler?(exitCode)
            }
        }

        process?.onExit = nil
        process?.onReady = nil
        process?.onInteractive = nil
        process?.onTitle = nil
        process?.onAttention = nil
        if process?.isRunning == true {
            process?.terminate()
        }
        process = next
        presentationRevision += 1
        diagnostics?.markLauncherPrepared(path: launch.launcherPath)
        providerInterfaceShown = false
        providerExitedBeforeReadiness = false
        phase = .starting
        followStartStep()

        do {
            try next.start(launch)
            guard next.isRunning else { throw EmbeddedTerminalProcessError.couldNotStart }
            diagnostics?.recordChildPID(next.childPID)
        } catch {
            next.onExit = nil
            next.onReady = nil
            next.onInteractive = nil
            next.onTitle = nil
            next.onAttention = nil
            next.terminate()
            diagnostics?.markSetupFailed(message: error.localizedDescription)
            RelayDiagnostics.shared.record(
                process: "provider",
                phase: "provider_readiness",
                outcome: "failed",
                correlationID: supportCorrelationID ?? launch.diagnosticsCorrelationID,
                provider: providerKey,
                summary: error.localizedDescription,
                attributes: ["error_code": "process_start_failed"]
            )
            phase = .failed(error.localizedDescription)
            throw error
        }
    }

    func markExternal(providerName: String, workingDirectory: String) {
        self.providerName = providerName
        self.workingDirectory = workingDirectory
        terminalTitle = "Terminal.app"
        phase = .external
    }

    func markFailed(_ error: Error) {
        if case .failed = phase { return }
        diagnostics?.markSetupFailed(message: error.localizedDescription)
        phase = .failed(error.localizedDescription)
    }

    func end() {
        deliveryBlocked = false
        inboxRecoveryBlocker = nil
        process?.onInboxRecoveryBlocked = nil
        process?.onDeliveryBlocked = nil
        process?.onExit = nil
        process?.onReady = nil
        process?.onInteractive = nil
        process?.onTitle = nil
        process?.onAttention = nil
        if process?.isRunning == true {
            diagnostics?.markAppRequestedStop()
            process?.terminate()
        }
        phase = .ended
    }

    func shutdown() {
        deliveryBlocked = false
        inboxRecoveryBlocker = nil
        process?.onInboxRecoveryBlocked = nil
        process?.onDeliveryBlocked = nil
        process?.onExit = nil
        process?.onReady = nil
        process?.onInteractive = nil
        process?.onTitle = nil
        process?.onAttention = nil
        if process?.isRunning == true {
            diagnostics?.markAppRequestedStop()
            process?.terminate()
        }
        process = nil
        presentationRevision += 1
        phase = .idle
    }

    func focus() {
        process?.focus()
    }

    func requestDeliveryRecovery() -> Bool {
        guard deliveryBlocked, isEmbeddedProcessRunning else { return false }
        return process?.requestDeliveryRecovery() == true
    }

    func skipUncertainMessage(_ blocker: InboxRecoveryBlocker) {
        guard isEmbeddedProcessRunning, inboxRecoveryBlocker == blocker else { return }
        let sent = process?.skipUncertainMessage(blocker) == true
        deliveryRecoveryMessage = sent
            ? "Skip requested. If this notice remains, the message is still blocked; an active turn or changed ownership prevents skipping it."
            : "Could not send recovery request. The uncertain message and queue are unchanged."
    }

    func updateTitle(_ title: String) {
        terminalTitle = title
    }

    static func decodeWaitStatus(_ rawStatus: Int32?) -> Int32? {
        guard let rawStatus else { return nil }
        let signalBits = rawStatus & 0x7f
        guard signalBits == 0 else { return nil }
        return (rawStatus >> 8) & 0xff
    }

    static func terminationSignal(_ rawStatus: Int32?) -> Int32? {
        guard let rawStatus else { return nil }
        let signal = rawStatus & 0x7f
        return signal == 0 ? nil : signal
    }

    static func earlyExitMessage(providerName: String, rawStatus: Int32?) -> String {
        let outcome: String
        if let exitCode = decodeWaitStatus(rawStatus) {
            outcome = "exited with code \(exitCode)"
        } else if let signal = terminationSignal(rawStatus) {
            outcome = "terminated by signal \(signal)"
        } else {
            outcome = "exited"
        }
        return "\(providerName) \(outcome) during interactive provider readiness. Relay Runner stopped the orphaned voice bridge; start a new session to retry."
    }

    static func launchFailureMessage(
        providerName: String,
        rawStatus: Int32?,
        bridgeSocketOutcome: String?
    ) -> String {
        if bridgeSocketOutcome == "timeout" {
            return "The voice bridge socket timed out before \(providerName) started. Relay Runner cleaned up the partial session; start a new session to retry."
        }
        if decodeWaitStatus(rawStatus) == ProcessManager.claudeSubscriptionGateExitCode {
            return "Relay Runner couldn't verify your Claude subscription. Complete sign-in or resolve the configuration issue shown in the terminal, then start a new session to retry."
        }
        if decodeWaitStatus(rawStatus) == ProcessManager.codexLoginGateExitCode {
            return "Codex sign-in did not complete. Start a new session to sign in with your ChatGPT subscription and retry."
        }
        let outcome = decodeWaitStatus(rawStatus).map { " with code \($0)" } ?? ""
        return "The session launcher exited\(outcome) before \(providerName) started. Relay Runner cleaned up the partial session; start a new session to retry."
    }
}

final class RelayTerminalView: TerminalView {
    /// Local-only terminal commands (Ghostty/Terminal.app defaults). None of
    /// them write to the PTY except paste, which goes through `send`.
    enum KeyCommand: Equatable {
        case copy, paste, selectAll
        case find, findNext, findPrevious
        case clearScrollback
        case zoomIn, zoomOut, zoomReset
        case scrollPageUp, scrollPageDown, scrollToTop, scrollToBottom
    }

    /// A macOS line-editing key. Movement and selection are not prompt text;
    /// deletions reach the unsent-prompt tracker as edits.
    enum EditingKey: Equatable {
        case navigation([UInt8])
        case edit([UInt8])
    }

    static let baseFontSize: CGFloat = 13
    static let fontSizeRange: ClosedRange<CGFloat> = 9...24
    static let scrollbackLines = 10_000

    private(set) var isSendingTerminalResponse = false
    private(set) var isSendingNavigationShortcut = false
    private var defersFocusReports = false
    private var deferredFocusReport: [UInt8]?
    private var navigationKeyMonitor: Any?
    private var handledKeyDownCodes: Set<UInt16> = []
    /// Codex ignores Shift-modified arrows, so for Codex they send the
    /// unshifted movement instead of doing nothing.
    var sendsShiftSelectionKeys = true
    private var rendererActivationAttempted = false
    private var bellFlashLayer: CALayer?
    /// Which hosted CLI's prompt layout Shift-arrow selection reads; nil
    /// leaves Shift-arrows to `editingKey`.
    var promptStyle: RelayPromptLayout.Style?
    /// True while human keys are held back from the CLI, so the screen
    /// will not follow selection presses.
    var inputIsBuffered: () -> Bool = { false }
    var promptSelection: RelayPromptSelection?
    var promptSelectionCheck: DispatchWorkItem?
    var promptSelectionCheckDate: Date?
    var promptSelectionFailed = false
    var promptSelectionLayers: [CALayer] = []
    /// RR-632: true while the chat's split shows this terminal as output only,
    /// hiding the CLI's own prompt, input rules and status line.
    var hidesInputChrome = false {
        didSet {
            guard hidesInputChrome != oldValue else { return }
            measureInputChrome()
        }
    }
    /// The scrollback line the CLI's input starts on, from the last reading.
    var inputChromeLine: Int?
    var inputChromeMeasure: DispatchWorkItem?
    var reportedHiddenInputRows = 0
    /// When the grid last changed size. The CLI redraws its input a moment
    /// after a resize; until then the rows it covered stay hidden.
    var lastInputChromeResize: Date?
    /// Called when the hidden rows change, so the host clips again.
    var onInputChromeChange: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        hideScrollers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
        hideScrollers()
    }

    /// The Workspace shows no scrollbars, the terminal's included.
    private func hideScrollers() {
        for case let scroller as NSScroller in subviews { scroller.isHidden = true }
    }

    deinit {
        uninstallNavigationKeyMonitor()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            uninstallNavigationKeyMonitor()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hideScrollers()
        installNavigationKeyMonitorIfNeeded()
        configureRendererFromEnvironmentIfNeeded()
    }

    @discardableResult
    func configureRendererFromEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment,
        activateMetal: (() throws -> Void)? = nil
    ) -> Bool {
        guard environment["RELAY_RUNNER_TERMINAL_RENDERER"] == "metal" else { return false }
        do {
            if let activateMetal {
                try activateMetal()
            } else {
                try setUseMetal(true)
            }
            return isUsingMetalRenderer
        } catch {
            try? setUseMetal(false)
            NSLog("Relay Runner: SwiftTerm Metal activation failed; using CoreGraphics (%@)", String(describing: error))
            return false
        }
    }

    override func mouseDown(with event: NSEvent) {
        clearPromptSelection()
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // AppKit offers key equivalents to every view in the window. While
        // another view has the keyboard (the chat's text box), its Command
        // keys are its own, not the terminal's.
        if let responder = window?.firstResponder, responder !== self {
            return super.performKeyEquivalent(with: event)
        }
        if handlePromptSelectionKey(event) || handleEditingKey(event) || handleKeyCommand(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func copy(_ sender: Any) {
        guard let selection = promptSelection, !selection.range.isEmpty else {
            super.copy(sender)
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(selection.layout.text(selection.range), forType: .string)
    }

    override func paste(_ sender: Any) {
        // Pasting over a prompt selection replaces it.
        deletePromptSelection()
        super.paste(sender)
    }

    override func scrolled(source terminal: Terminal, yDisp: Int) {
        clearPromptSelection()
        super.scrolled(source: terminal, yDisp: yDisp)
        updateEdgeFade()
        if hidesInputChrome { measureInputChrome() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if promptSelection != nil { clearPromptSelection() }
        updateEdgeFade()
        if hidesInputChrome { lastInputChromeResize = Date() }
        scheduleInputChromeMeasure()
    }

    /// Lines scrolled past either edge fade out instead of being cut off.
    private let edgeFadeMask: CAGradientLayer = {
        let mask = CAGradientLayer()
        mask.startPoint = CGPoint(x: 0.5, y: 0)
        mask.endPoint = CGPoint(x: 0.5, y: 1)
        mask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        mask.locations = [0, 0, 1, 1]
        return mask
    }()

    /// An edge fades only while there are lines beyond it: the top once there
    /// is scrollback above, the bottom while scrolled back from the newest line.
    private func updateEdgeFade() {
        guard let layer else { return }
        if layer.mask !== edgeFadeMask { layer.mask = edgeFadeMask }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        edgeFadeMask.frame = bounds
        let height = bounds.height
        guard height > 0, canScroll else {
            edgeFadeMask.locations = [0, 0, 1, 1]
            return
        }
        let fade = Double(min(RelayScrollEdgeFade.length, height / 2) / height)
        let position = scrollPosition
        let topFade = position > 0 ? fade : 0
        let bottomFade = position < 1 ? fade : 0
        // The gradient runs along the layer's y axis, which a flipped view
        // starts at the top.
        let (startFade, endFade) = isFlipped ? (topFade, bottomFade) : (bottomFade, topFade)
        edgeFadeMask.locations = [0, NSNumber(value: startFade), NSNumber(value: 1 - endFade), 1]
    }

    override func send(source: Terminal, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        if defersFocusReports,
           bytes == [27, 91, 73] || bytes == [27, 91, 79]
                || bytes == [155, 73] || bytes == [155, 79] {
            deferredFocusReport = bytes
            return
        }
        isSendingTerminalResponse = true
        defer { isSendingTerminalResponse = false }
        super.send(source: source, data: data)
    }

    /// A focus report arriving while the provider starts or reads a paste can
    /// become literal composer text. Other terminal replies still flow normally.
    func deferFocusReports(_ deferred: Bool) {
        defersFocusReports = deferred
        guard !deferred, let report = deferredFocusReport else { return }
        deferredFocusReport = nil
        send(source: getTerminal(), data: ArraySlice(report))
    }

    @discardableResult
    func handleEditingKey(_ event: NSEvent) -> Bool {
        let terminal = getTerminal()
        guard let key = Self.editingKey(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            kitty: !terminal.keyboardEnhancementFlags.isEmpty,
            applicationCursor: terminal.applicationCursor,
            sendsShiftSelectionKeys: sendsShiftSelectionKeys
        ) else { return false }
        switch key {
        case .navigation(let payload):
            sendNavigationShortcut(payload)
        case .edit(let payload):
            send(data: ArraySlice(payload))
        }
        return true
    }

    func sendNavigationShortcut(_ payload: [UInt8]) {
        isSendingNavigationShortcut = true
        defer { isSendingNavigationShortcut = false }
        send(data: ArraySlice(payload))
    }

    /// RR-409: SwiftTerm turns Shift-arrows, Option-Delete and Cmd-Delete into
    /// AppKit selectors it drops ("Unhandle selector"), and in Kitty mode it
    /// encodes Cmd as Super, which Codex ignores. These keys are encoded here
    /// instead, in the form both hosted CLIs accept. Either Option key counts:
    /// arrows and Delete compose no characters.
    static func editingKey(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        kitty: Bool,
        applicationCursor: Bool = false,
        sendsShiftSelectionKeys: Bool = true
    ) -> EditingKey? {
        var flags = modifierFlags.intersection([.command, .option, .control, .shift])
        switch keyCode {
        case 123, 124:
            let left = keyCode == 123
            let final: UInt8 = left ? 68 : 67 // D / C
            if flags.contains(.shift), !sendsShiftSelectionKeys {
                flags.remove(.shift)
                if flags.isEmpty {
                    return .navigation(applicationCursor ? [27, 79, final] : [27, 91, final])
                }
            }
            switch flags {
            case .option:
                return .navigation(kitty ? csi("1;3", final) : (left ? [27, 98] : [27, 102])) // Alt-arrow / Esc-b, Esc-f.
            case .command:
                return .navigation(kitty ? csi(left ? "97;5" : "101;5", 117) : (left ? [1] : [5])) // Ctrl-A / Ctrl-E.
            case .shift:
                return .navigation(csi("1;2", final))
            case [.shift, .option]:
                return .navigation(csi("1;4", final))
            case [.shift, .command]:
                return .navigation(csi("1;10", final))
            default:
                return nil
            }
        case 51: // Delete
            switch flags {
            case .option:
                return .edit(kitty ? csi("127;3", 117) : [27, 127]) // Alt-Backspace / Esc-DEL.
            case .command:
                return .edit(kitty ? csi("117;5", 117) : [21]) // Ctrl-U.
            default:
                return nil
            }
        case 117: // Forward Delete (Fn-Delete)
            return flags == .option ? .edit(kitty ? csi("100;3", 117) : [27, 100]) : nil // Alt-d / Esc-d.
        case 6: // Z
            // Command-Z is the CLI's own undo, Ctrl-_ (Ctrl-Shift-minus).
            return flags == .command ? .edit(kitty ? csi("45;6", 117) : [31]) : nil
        default:
            return nil
        }
    }

    private static func csi(_ parameters: String, _ final: UInt8) -> [UInt8] {
        [27, 91] + Array(parameters.utf8) + [final]
    }

    private func installNavigationKeyMonitorIfNeeded() {
        guard window != nil, navigationKeyMonitor == nil else { return }
        navigationKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self,
                  event.window === self.window,
                  self.window?.firstResponder === self else {
                return event
            }
            if event.type == .keyUp {
                // SwiftTerm would report a Kitty release for a press it never saw.
                return self.handledKeyDownCodes.remove(event.keyCode) == nil ? event : nil
            }
            // SwiftTerm's keyDown is not overridable; set Meta per event so
            // right Option still composes characters (e.g. UK Option-3 = #).
            self.optionAsMetaKey = Self.optionActsAsMeta(rawModifierFlags: event.modifierFlags.rawValue)
            guard self.handlePromptSelectionKey(event) || self.handleEditingKey(event) || self.handleKeyCommand(event) else {
                self.handledKeyDownCodes.remove(event.keyCode)
                return event
            }
            self.handledKeyDownCodes.insert(event.keyCode)
            return nil
        }
    }

    @discardableResult
    func handleKeyCommand(_ event: NSEvent) -> Bool {
        guard let command = Self.keyCommand(for: event) else { return false }
        perform(command)
        return true
    }

    func perform(_ command: KeyCommand) {
        switch command {
        case .copy:
            if hasPromptSelection || selectionActive { copy(self) }
        case .paste:
            paste(self)
        case .selectAll:
            selectAll(nil)
        case .find:
            performFindPanelAction(Self.findMenuItem(.showFindPanel))
        case .findNext:
            performFindPanelAction(Self.findMenuItem(.next))
        case .findPrevious:
            performFindPanelAction(Self.findMenuItem(.previous))
        case .clearScrollback:
            // CSI 3J is parsed locally; nothing reaches the provider.
            feed(text: "\u{1B}[3J")
        case .zoomIn, .zoomOut, .zoomReset:
            clearPromptSelection()
            let size = Self.zoomedFontSize(from: font.pointSize, command: command)
            if size != font.pointSize {
                font = AppTypography.terminalGridFont(size: size, weight: .regular)
            }
        case .scrollPageUp:
            scrollUp(lines: max(1, getTerminal().rows - 1))
        case .scrollPageDown:
            scrollDown(lines: max(1, getTerminal().rows - 1))
        case .scrollToTop:
            scrollTo(row: 0)
        case .scrollToBottom:
            scrollDown(lines: Int(Int32.max))
        }
    }

    static func keyCommand(for event: NSEvent) -> KeyCommand? {
        keyCommand(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifierFlags: event.modifierFlags
        )
    }

    static func keyCommand(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> KeyCommand? {
        let flags = modifierFlags.intersection([.command, .option, .control, .shift])
        let key = charactersIgnoringModifiers?.lowercased() ?? ""
        switch flags {
        case .command:
            switch keyCode {
            case 115: return .scrollToTop // Home
            case 119: return .scrollToBottom // End
            default: break
            }
            switch key {
            case "c": return .copy
            case "v": return .paste
            case "a": return .selectAll
            case "f": return .find
            case "g": return .findNext
            case "k": return .clearScrollback
            case "=", "+": return .zoomIn
            case "-": return .zoomOut
            case "0": return .zoomReset
            default: return nil
            }
        case [.command, .shift]:
            switch key {
            case "g": return .findPrevious
            case "=", "+": return .zoomIn
            default: return nil
            }
        case .shift:
            switch keyCode {
            case 116: return .scrollPageUp
            case 121: return .scrollPageDown
            default: return nil
            }
        default:
            return nil
        }
    }

    static func zoomedFontSize(from current: CGFloat, command: KeyCommand) -> CGFloat {
        let target: CGFloat
        switch command {
        case .zoomIn: target = current + 1
        case .zoomOut: target = current - 1
        case .zoomReset: target = baseFontSize
        default: return current
        }
        return min(max(target, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    /// Left Option is Meta (Esc-prefix); right Option alone keeps the macOS
    /// character layer, matching Ghostty's `macos-option-as-alt = left`.
    static func optionActsAsMeta(rawModifierFlags: UInt) -> Bool {
        let leftOption: UInt = 0x20 // NX_DEVICELALTKEYMASK
        let rightOption: UInt = 0x40 // NX_DEVICERALTKEYMASK
        return !(rawModifierFlags & rightOption != 0 && rawModifierFlags & leftOption == 0)
    }

    private static func findMenuItem(_ action: NSFindPanelAction) -> NSMenuItem {
        let item = NSMenuItem()
        item.tag = Int(action.rawValue)
        return item
    }

    // MARK: Visual bell

    func flashBell() {
        guard let layer else { return }
        let flash = bellFlashLayer ?? {
            let flash = CALayer()
            flash.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
            flash.opacity = 0
            layer.addSublayer(flash)
            bellFlashLayer = flash
            return flash
        }()
        flash.frame = layer.bounds
        flash.zPosition = 1_000
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.12 : 0.3
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        flash.add(fade, forKey: "bell")
    }

    // MARK: File drag-and-drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.droppedFileURLs(sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.droppedFileURLs(sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        let payload = Self.dropPayload(
            paths: urls.map(\.path),
            bracketedPaste: getTerminal().bracketedPasteMode
        )
        clearPromptSelection()
        send(data: ArraySlice(Array(payload.utf8)))
        window?.makeFirstResponder(self)
        return true
    }

    private static func droppedFileURLs(_ pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
    }

    /// Paths are shell-escaped and space-separated with a trailing space, as
    /// Terminal.app and Ghostty insert them.
    static func dropPayload(paths: [String], bracketedPaste: Bool) -> String {
        let text = paths.map(shellEscapedPath).joined(separator: " ") + " "
        return bracketedPaste ? "\u{1B}[200~" + text + "\u{1B}[201~" : text
    }

    static func shellEscapedPath(_ path: String) -> String {
        let special: Set<Character> = [
            "\\", " ", "\t", "'", "\"", "(", ")", "[", "]", "{", "}", "<", ">",
            "`", "!", "#", "$", "&", ";", "|", "*", "?",
        ]
        var escaped = ""
        for character in path {
            if special.contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    private func configureRendererFromEnvironmentIfNeeded() {
        guard !rendererActivationAttempted else { return }
        rendererActivationAttempted = true
        _ = configureRendererFromEnvironment()
    }

    private func uninstallNavigationKeyMonitor() {
        guard let navigationKeyMonitor else { return }
        NSEvent.removeMonitor(navigationKeyMonitor)
        self.navigationKeyMonitor = nil
    }
}

/// Bell and OSC 9 / OSC 777 desktop notifications. A focused terminal gets
/// a visual flash; otherwise a rate-limited macOS notification is posted.
enum RelayTerminalAttention {
    struct Notification: Equatable {
        var title: String
        var body: String
    }

    enum OSC9: Equatable {
        case progress(Terminal.ProgressReport)
        case notification(Notification)
    }

    struct RateLimiter {
        static let minimumInterval: TimeInterval = 5
        private var lastAllowed: Date?

        mutating func allows(now: Date) -> Bool {
            if let lastAllowed, now.timeIntervalSince(lastAllowed) < Self.minimumInterval {
                return false
            }
            lastAllowed = now
            return true
        }
    }

    /// `OSC 777 ; notify ; title ; body`
    static func parseOSC777(_ data: ArraySlice<UInt8>) -> Notification? {
        let parts = String(decoding: data, as: UTF8.self)
            .split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == "notify" else { return nil }
        let title = String(parts[1])
        let body = parts.count > 2 ? String(parts[2]) : ""
        guard !(title.isEmpty && body.isEmpty) else { return nil }
        return Notification(title: title.isEmpty ? "Relay session" : title, body: body)
    }

    /// `OSC 9 ; body` is an iTerm2 notification; `OSC 9 ; 4 ; state ; progress`
    /// is a ConEmu progress report (re-dispatched, since a custom handler
    /// replaces SwiftTerm's built-in one). Other ConEmu `OSC 9 ; n ; ...`
    /// subcommands are ignored.
    static func parseOSC9(_ data: ArraySlice<UInt8>) -> OSC9? {
        let text = String(decoding: data, as: UTF8.self)
        let parts = text.split(separator: ";", omittingEmptySubsequences: false)
        if parts.count >= 2, let subcommand = Int(parts[0]) {
            guard subcommand == 4,
                  parts[1].count == 1,
                  let rawState = Int(parts[1]),
                  let state = Terminal.ProgressReportState(rawValue: rawState) else { return nil }
            var progress: UInt8?
            if parts.count >= 3, !parts[2].isEmpty {
                guard let value = Int(parts[2]) else { return nil }
                progress = UInt8(max(0, min(value, 100)))
            } else if state == .set {
                progress = 0
            }
            return .progress(Terminal.ProgressReport(state: state, progress: state == .remove ? nil : progress))
        }
        guard !text.isEmpty, Int(text) == nil else { return nil }
        return .notification(Notification(title: "Relay session", body: text))
    }

    static func post(_ notification: Notification) {
        // UNUserNotificationCenter traps outside an app bundle (tests, CLI).
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "relay-terminal-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

/// SwiftTerm adapter with OSC 52 clipboard access denied. Explicit user copy
/// and paste still use TerminalView's normal AppKit commands.
struct RelayTerminalInputTracker: Equatable {
    enum Transition: Equatable {
        case none
        case draftChanged
        case submitted(pendingByteCount: Int)
        case cleared(pendingByteCount: Int)
    }

    private struct InputUnit: Equatable {
        var byteCount: Int
        var isWhitespace: Bool
    }

    private(set) var pendingByteCount = 0
    private var pendingInputUnits: [InputUnit] = []

    var hasUnsubmittedInput: Bool { pendingByteCount > 0 }
    /// Characters in the draft: how many Backspaces it takes to empty.
    var pendingUnitCount: Int { pendingInputUnits.count }

    @discardableResult
    mutating func record(data: ArraySlice<UInt8>) -> Transition {
        if let transition = recordKittyKeyEvent(data) { return transition }
        if let transition = recordEditingSequence(data) { return transition }
        if isNavigationShortcut(data) || isTerminalControlSequence(data) { return .none }

        var transition: Transition = .none
        let bytes = Array(data)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 3, 21:
                // Ctrl-C / Ctrl-U clears a partial prompt in both Codex and Claude.
                let previousCount = clearPendingInput()
                transition = .cleared(pendingByteCount: previousCount)
            case 10, 13:
                let previousCount = clearPendingInput()
                transition = .submitted(pendingByteCount: previousCount)
            case 8, 127:
                removeLastPendingInputUnit()
                if transition == .none { transition = .draftChanged }
            case 23:
                // Ctrl-W deletes the previous word in both Codex and Claude.
                removeLastPendingWord()
                if transition == .none { transition = .draftChanged }
            case 9, 32...126:
                appendPendingInputUnit(byteCount: 1, isWhitespace: byte == 9 || byte == 32)
                if transition == .none { transition = .draftChanged }
            case 0xc2...0xf4:
                let expectedLength: Int
                switch byte {
                case 0xc2...0xdf: expectedLength = 2
                case 0xe0...0xef: expectedLength = 3
                default: expectedLength = 4
                }
                let byteCount = min(expectedLength, bytes.count - index)
                appendPendingInputUnit(byteCount: byteCount)
                index += byteCount - 1
                if transition == .none { transition = .draftChanged }
            case 0x80...0xff:
                appendPendingInputUnit(byteCount: 1)
                if transition == .none { transition = .draftChanged }
            default:
                break
            }
            index += 1
        }
        return transition
    }

    /// Meta (Esc-prefixed) keys and forward deletes. Esc-b / Esc-f and other
    /// Meta commands are not prompt text.
    private mutating func recordEditingSequence(_ data: ArraySlice<UInt8>) -> Transition? {
        let bytes = Array(data)
        if bytes == [27, 127] || bytes == [27, 8] {
            removeLastPendingWord()
            return .draftChanged
        }
        if bytes == [27, 100] { return .draftChanged } // Esc-d deletes the next word.
        // Forward Delete with or without modifiers: CSI 3 ~ / CSI 3 ; m ~.
        if bytes.count >= 4, bytes[0] == 27, bytes[1] == 91, bytes[2] == 51, bytes.last == 126,
           bytes.count == 4 || bytes[3] == 59 {
            return .draftChanged
        }
        if bytes.count == 2, bytes[0] == 27, (32...126).contains(bytes[1]) { return Transition.none }
        return nil
    }

    private func isNavigationShortcut(_ data: ArraySlice<UInt8>) -> Bool {
        let bytes = Array(data)
        return bytes == [27, 98] || bytes == [27, 102] || bytes == [1] || bytes == [5]
    }

    private func isTerminalControlSequence(_ data: ArraySlice<UInt8>) -> Bool {
        let bytes = Array(data)
        guard bytes.count >= 3, bytes[0] == 27 else { return false }
        if bytes[1] == 91 {
            return bytes[2..<bytes.count - 1].allSatisfy { (0x20...0x3f).contains($0) }
                && (0x40...0x7e).contains(bytes[bytes.count - 1])
        }
        return bytes.count == 3
            && bytes[1] == 79
            && (0x40...0x7e).contains(bytes[2])
    }

    private mutating func recordKittyKeyEvent(_ data: ArraySlice<UInt8>) -> Transition? {
        guard data.count >= 4,
              data[data.startIndex] == 27,
              data[data.index(after: data.startIndex)] == 91,
              data[data.index(before: data.endIndex)] == 117 else {
            return nil
        }

        let bodyStart = data.index(data.startIndex, offsetBy: 2)
        let bodyEnd = data.index(before: data.endIndex)
        let fields = String(decoding: data[bodyStart..<bodyEnd], as: UTF8.self)
            .split(separator: ";", omittingEmptySubsequences: false)
        guard let keyField = fields.first,
              let keyCode = Int(keyField.split(separator: ":", omittingEmptySubsequences: false)[0]) else {
            return nil
        }

        let modifierField = fields.count > 1 ? fields[1] : ""
        let modifierParts = modifierField.split(separator: ":", omittingEmptySubsequences: false)
        let modifierMask = max(0, (Int(modifierParts.first ?? "") ?? 1) - 1)
        let eventType = modifierParts.count > 1 ? Int(modifierParts[1]) ?? 1 : 1
        if eventType == 3 { return Transition.none }

        let controlIsPressed = modifierMask & 4 != 0
        if controlIsPressed {
            if keyCode == 99 || keyCode == 117 {
                let previousCount = clearPendingInput()
                return .cleared(pendingByteCount: previousCount)
            }
            if keyCode == 119 {
                removeLastPendingWord()
                return .draftChanged
            }
            return Transition.none
        }
        // Alt, Super, Hyper and Meta keys are commands, not prompt text.
        if modifierMask & (2 | 8 | 16 | 32) != 0 {
            switch keyCode {
            case 8, 127:
                // Super-Backspace deletes to the line start; Alt-Backspace a word.
                if modifierMask & 8 != 0 {
                    let previousCount = clearPendingInput()
                    return .cleared(pendingByteCount: previousCount)
                }
                removeLastPendingWord()
                return .draftChanged
            case 100 where modifierMask & 2 != 0:
                return .draftChanged
            default:
                return Transition.none
            }
        }

        switch keyCode {
        case 3, 21:
            let previousCount = clearPendingInput()
            return .cleared(pendingByteCount: previousCount)
        case 10, 13:
            let previousCount = clearPendingInput()
            return .submitted(pendingByteCount: previousCount)
        case 8, 127:
            removeLastPendingInputUnit()
            return .draftChanged
        case 9:
            appendPendingInputUnit(byteCount: 1, isWhitespace: true)
            return .draftChanged
        case 32...0x10ffff where !(0xe000...0xf8ff).contains(keyCode):
            if let scalar = UnicodeScalar(keyCode) {
                appendPendingInputUnit(
                    byteCount: String(scalar).utf8.count,
                    isWhitespace: scalar.properties.isWhitespace
                )
                return .draftChanged
            }
            return Transition.none
        default:
            return Transition.none
        }
    }

    private mutating func appendPendingInputUnit(byteCount: Int, isWhitespace: Bool = false) {
        let count = max(1, byteCount)
        pendingInputUnits.append(InputUnit(byteCount: count, isWhitespace: isWhitespace))
        pendingByteCount += count
    }

    private mutating func removeLastPendingInputUnit() {
        guard let removed = pendingInputUnits.popLast() else {
            pendingByteCount = 0
            return
        }
        pendingByteCount = max(0, pendingByteCount - removed.byteCount)
    }

    /// Trailing whitespace, then the word before it, as readline's
    /// backward-kill-word does.
    private mutating func removeLastPendingWord() {
        guard !pendingInputUnits.isEmpty else {
            pendingByteCount = 0
            return
        }
        while pendingInputUnits.last?.isWhitespace == true { removeLastPendingInputUnit() }
        while let last = pendingInputUnits.last, !last.isWhitespace { removeLastPendingInputUnit() }
    }

    @discardableResult
    private mutating func clearPendingInput() -> Int {
        let previousCount = pendingByteCount
        pendingByteCount = 0
        pendingInputUnits.removeAll(keepingCapacity: true)
        return previousCount
    }
}

/// RR-122/RR-163/RR-211/RR-218/RR-222/RR-238 each guarded one edge of
/// app-owned delivery, but their independent input counter, active-turn check,
/// submit timeout, and recovery writes did not share command ownership. This
/// state machine is the sole owner from ready-file observation through an exact
/// provider acknowledgement or a process-terminal failure.
final class RelayVoiceCommandDelivery {
    struct Paths: Equatable {
        var command = "/tmp/voice_cmd_ready"
        var metadata = "/tmp/voice_cmd_ready.meta"
        var claimed = "/tmp/voice_cmd_claimed.json"
        var consumerAcknowledgement = "/tmp/voice_cmd_manual_ack.json"
        var commandState = "/tmp/voice_command_state.json"
        var providerTurns = "/tmp/voice_provider_turns_v2.json"
        var manualSubmissions = "/tmp/relay_terminal_manual_submission.json"
        var deliveryEvents = "/tmp/relay_terminal_delivery_events.jsonl"
        var actionJournal = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("relay-runner/command-actions/events.jsonl")
            .path
        var voiceInput = "/tmp/voice_in.fifo"
        var heartbeat = "/tmp/voice_bridge_heartbeat"
    }

    struct ClaimedCommand: Equatable {
        let text: String
        let metadata: Data?
    }

    private struct RelayCommandKey: Equatable {
        let seq: Int
        let id: String
        let provider: String?
        let intentID: String?

        static func == (lhs: RelayCommandKey, rhs: RelayCommandKey) -> Bool {
            guard lhs.seq == rhs.seq && lhs.id == rhs.id else { return false }
            if lhs.intentID != nil || rhs.intentID != nil {
                return lhs.intentID == rhs.intentID
            }
            return true
        }
    }

    private struct PendingSubmission: Equatable {
        let key: RelayCommandKey
        let events: [[UInt8]]
        let submittedAt: Date
        /// Submitted into a turn that was already running: the provider
        /// holds the message until its current step ends.
        var steering = false
        /// A command for the CLI itself, such as `/context`, and its
        /// metadata: acknowledged once submitted, since a built-in command
        /// starts no provider turn to acknowledge it.
        var terminalCommand: (text: String, metadata: Data?)?

        static func == (lhs: PendingSubmission, rhs: PendingSubmission) -> Bool {
            lhs.key == rhs.key && lhs.events == rhs.events && lhs.submittedAt == rhs.submittedAt
                && lhs.steering == rhs.steering && lhs.terminalCommand?.text == rhs.terminalCommand?.text
        }
    }

    private struct BufferedManualInput: Equatable {
        let key: RelayCommandKey
        var events: [[UInt8]] = []
        var voiceBoundaryReached = false

        var pendingByteCount: Int {
            events.reduce(0) { $0 + $1.count }
        }
    }

    private enum SafeBoundaryReason: String, Equatable {
        case manualSubmission = "manual_submission"
        case manualDraftCleared = "manual_draft_cleared"
        case providerTurn = "provider_turn"
        case providerPreemption = "provider_preemption"
        /// A question, approval or picker has replaced the provider's prompt box.
        case providerDialog = "provider_dialog"
    }

    private struct ManualBoundary: Equatable {
        let startedAt: Date
        let reason: SafeBoundaryReason
    }

    private struct Deferral: Equatable {
        let key: RelayCommandKey
        let queuedAt: Date
        let barrierStartedAt: Date?
        let reason: SafeBoundaryReason?
        var lastDiagnosticAt: Date
    }

    private enum DeliveryState: Equatable {
        case idle
        case queued(key: RelayCommandKey, since: Date)
        case blockedByDraft(Deferral)
        case waitingForSafeBoundary(Deferral)
        case promptWritten(PendingSubmission)
        case awaitingAcknowledgement(PendingSubmission)
        case recovering(PendingSubmission, since: Date)
        case blocked(PendingSubmission)
        case acknowledged(RelayCommandKey)
        case superseded(RelayCommandKey)
        case terminalFailure(RelayCommandKey)

        var isTerminal: Bool {
            switch self {
            case .acknowledged, .superseded, .terminalFailure:
                return true
            default:
                return false
            }
        }
    }

    typealias Send = (ArraySlice<UInt8>) -> Void
    typealias TransportSend = (ArraySlice<UInt8>, @escaping () -> Void) -> Void
    typealias Schedule = (TimeInterval, DispatchQueue, @escaping () -> Void) -> Void

    private let paths: Paths
    private let send: Send
    private let transportSend: TransportSend
    private let promptSend: TransportSend
    private let schedule: Schedule
    private let submitDelay: TimeInterval
    private let acknowledgementTimeout: TimeInterval
    private let recoveryTimeout: TimeInterval
    private let onDeliveryBlocked: (Bool) -> Void
    private let onInboxRecoveryBlocked: (InboxRecoveryBlocker?) -> Void
    private let onProviderTurnFinished: () -> Void
    private let onTerminalCommandSubmitted: (String, Data?) -> Void
    private let onTerminalCommandWillSubmit: () -> Void
    private var inboxRecoveryBlocker: InboxRecoveryBlocker?
    private let clearedDraftSafetyDelay: TimeInterval
    private let deferralDiagnosticInterval: TimeInterval
    private let isRunning: () -> Bool
    private let fileManager: FileManager
    private let now: () -> Date
    private let providerSessionID: String?
    private let provider: String?
    private let appSessionID: String?
    private let recoveryGeneration: String?
    private let foregroundGateHandle: String?
    private let continuationAuthority: ([String: String]) -> Bool
    private let queue = DispatchQueue(label: "relay-runner.voice-command-delivery")
    private let queueKey = DispatchSpecificKey<UUID>()
    private let queueIdentity = UUID()
    private var timer: DispatchSourceTimer?
    private var inputTracker = RelayTerminalInputTracker()
    /// When the terminal draft last changed by the person's hand.
    private var draftTypedAt: Date?
    /// A voice prompt replaces a terminal draft nobody has touched for this
    /// long, so text left in the composer never holds voice back; a draft
    /// still being typed is left alone (user, 2026-12-14).
    static let draftSupersedeDelay: TimeInterval = 1
    private var continuationInputBuffer: [[UInt8]]?
    private let continuationCancellationLock = NSLock()
    private var insertedContinuation: (id: String, cancelled: Bool, humanInput: [[UInt8]])?
    typealias ContinuationCommit = (@escaping () -> Void) -> Bool
    typealias ContinuationEnterSend = (@escaping ContinuationCommit, @escaping (Bool) -> Void) -> Void
    private let continuationEnterSend: ContinuationEnterSend
    private var deliveryState: DeliveryState = .idle
    private var manualBoundary: ManualBoundary?
    private var bufferedManualInput: BufferedManualInput?
    private var deliveryOrder = 0
    private var lastProviderProgressAt: Date?
    private var lastProviderOutputAt: Date?
    private var providerTurnWasActive = false
    private var heartbeatTouchedAt: Date?
    private var pendingInterruptRelease: (nonce: String, sentAt: Date, turns: [[String: Any]])?
    private var interruptedTurnIdentities: Set<[String]> = []
    private var unconfirmedCommand: (key: RelayCommandKey, since: Date)?
    private let commandStateSyncGrace: TimeInterval
    private let dialogLock = NSLock()
    private var dialogShown = false

    /// Whether a question, approval or picker has replaced the provider's
    /// prompt box. Keys written then answer it instead of reaching the prompt,
    /// so a message waits until it closes (user, 2026-12-20: a message sent
    /// while a question was open stayed in the terminal's input unsent).
    var providerDialogShown: Bool {
        get { dialogLock.lock(); defer { dialogLock.unlock() }; return dialogShown }
        set { dialogLock.lock(); dialogShown = newValue; dialogLock.unlock() }
    }

    /// Escape closed a question the chat skipped. Claude Code ends the turn
    /// without a Stop hook, so the turn is released as an interrupt would be.
    func noteDialogInterrupt() {
        queue.async { [weak self] in self?.noteProviderInterrupt() }
    }

    /// Quiet PTY time that counts as the provider having returned to its prompt.
    static let providerIdleInterval: TimeInterval = 1.5
    /// Matches the completion hook's manual-submit evidence TTL: after this a
    /// UserPromptSubmit can no longer bind the submission to a manual turn.
    static let manualSubmitHookTimeout: TimeInterval = 10

    init(
        paths: Paths = Paths(),
        send: @escaping Send,
        transportSend: TransportSend? = nil,
        promptSend: TransportSend? = nil,
        submitDelay: TimeInterval = 0.12,
        acknowledgementTimeout: TimeInterval = 2.0,
        recoveryTimeout: TimeInterval = 10.0,
        onDeliveryBlocked: @escaping (Bool) -> Void = { _ in },
        onInboxRecoveryBlocked: @escaping (InboxRecoveryBlocker?) -> Void = { _ in },
        onProviderTurnFinished: @escaping () -> Void = {},
        onTerminalCommandSubmitted: @escaping (String, Data?) -> Void = { _, _ in },
        onTerminalCommandWillSubmit: @escaping () -> Void = {},
        clearedDraftSafetyDelay: TimeInterval = 0.25,
        deferralDiagnosticInterval: TimeInterval = 5.0,
        commandStateSyncGrace: TimeInterval = 2.0,
        schedule: @escaping Schedule = { delay, queue, work in
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        },
        isRunning: @escaping () -> Bool,
        fileManager: FileManager = .default,
        now: @escaping () -> Date = Date.init,
        providerSessionID: String? = nil,
        provider: String? = nil,
        appSessionID: String? = nil,
        recoveryGeneration: String? = nil,
        foregroundGateHandle: String? = nil,
        continuationAuthority: @escaping ([String: String]) -> Bool = { source in
            (try? ProcessManager.contextContinuationAuthority(operation: "check", source: source)["status"] as? String) == "ready"
        },
        continuationEnterSend: ContinuationEnterSend? = nil
    ) {
        self.continuationAuthority = continuationAuthority
        self.continuationEnterSend = continuationEnterSend ?? { commit, completion in
            completion(commit { send(ArraySlice([13])) })
        }
        self.paths = paths
        self.send = send
        self.transportSend = transportSend ?? { data, confirmation in
            send(data)
            confirmation()
        }
        self.promptSend = promptSend ?? self.transportSend
        self.submitDelay = submitDelay
        self.acknowledgementTimeout = acknowledgementTimeout
        self.recoveryTimeout = max(0, recoveryTimeout)
        self.onDeliveryBlocked = onDeliveryBlocked
        self.onInboxRecoveryBlocked = onInboxRecoveryBlocked
        self.onProviderTurnFinished = onProviderTurnFinished
        self.onTerminalCommandSubmitted = onTerminalCommandSubmitted
        self.onTerminalCommandWillSubmit = onTerminalCommandWillSubmit
        self.clearedDraftSafetyDelay = max(0, clearedDraftSafetyDelay)
        self.deferralDiagnosticInterval = max(0.25, deferralDiagnosticInterval)
        self.commandStateSyncGrace = max(0, commandStateSyncGrace)
        self.schedule = schedule
        self.isRunning = isRunning
        self.fileManager = fileManager
        self.now = now
        self.providerSessionID = providerSessionID
        self.provider = provider
        self.appSessionID = appSessionID
        self.recoveryGeneration = recoveryGeneration
        self.foregroundGateHandle = foregroundGateHandle
        queue.setSpecific(key: queueKey, value: queueIdentity)
    }

    func start() {
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(200))
            timer.setEventHandler { [weak self] in
                self?.claimAndSendIfPossible()
            }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    func providerProcessTerminated(releaseReason: String = "provider_process_terminated") {
        performOnDeliveryQueue {
            timer?.cancel()
            timer = nil
            if !completePendingSubmissionIfAcknowledged(), let pending = openSubmission {
                finalizePendingSubmission(pending, event: "provider_process_terminated")
            }
            releaseActiveProviderTurns(reason: releaseReason)
        }
    }

    /// RR-622: terminal output arrives on the main thread, once per chunk.
    /// It must not wait for the delivery queue, so the evidence is recorded
    /// there afterwards, in arrival order.
    func noteProviderOutput() {
        queue.async { [weak self] in
            self?.recordProviderOutputProgress()
        }
    }

    @discardableResult
    func recordProviderOutputProgress() -> Bool {
        var published = false
        performOnDeliveryQueue {
            let observedAt = now()
            lastProviderOutputAt = observedAt
            // PTY spinner frames can arrive many times per second. Five-second
            // evidence stays well inside the detector's 30-second grace.
            if let lastProviderProgressAt,
               observedAt.timeIntervalSince(lastProviderProgressAt) < 5 {
                return
            }
            lastProviderProgressAt = observedAt
            let activeRecords = providerTurnRecords().filter {
                ($0["state"] as? String) == "active"
                    && ($0["relay_command_id"] as? String)?.isEmpty == false
            }
            guard let record = activeRecords.max(by: { lhs, rhs in
                let lhsUpdated = (lhs["updated_at"] as? NSNumber)?.doubleValue ?? 0
                let rhsUpdated = (rhs["updated_at"] as? NSNumber)?.doubleValue ?? 0
                return lhsUpdated < rhsUpdated
            }),
                  let provider = record["provider"] as? String,
                  provider == "codex" || provider == "claude",
                  let relayCommandID = record["relay_command_id"] as? String else { return }
            var payload: [String: Any] = [
                "event": "provider_progress",
                "provider": provider,
                "relay_command_id": relayCommandID,
            ]
            if let appSessionID { payload["app_session_id"] = appSessionID }
            if let recoveryGeneration { payload["recovery_generation"] = recoveryGeneration }
            guard let data = try? JSONSerialization.data(
                withJSONObject: payload,
                options: [.sortedKeys]
            ), let json = String(data: data, encoding: .utf8) else { return }
            published = writeBridgeControlLine("__PROVIDER_TURN_EVENT__:\(json)")
        }
        return published
    }

    @discardableResult
    func recordUserInput(_ data: ArraySlice<UInt8>) -> Bool {
        let bytes = Array(data)
        guard !bytes.isEmpty else { return true }
        let recordedAt = now()
        // Signal before queue.sync: canonical authority lookup can hold the
        // delivery queue while the human types or cancels the inserted prompt.
        continuationCancellationLock.lock()
        if insertedContinuation != nil {
            insertedContinuation?.cancelled = true
            insertedContinuation?.humanInput.append(bytes)
            continuationCancellationLock.unlock()
            return false
        }
        continuationCancellationLock.unlock()
        return queue.sync {
            if continuationInputBuffer != nil {
                continuationCancellationLock.lock()
                insertedContinuation?.cancelled = true
                insertedContinuation?.humanInput.append(bytes)
                continuationCancellationLock.unlock()
                return false
            }
            if let key = manualInputBufferKey {
                bufferManualInput(bytes, key: key)
                return false
            }
            let transition = self.inputTracker.record(data: ArraySlice(bytes))
            if transition != .none { self.draftTypedAt = recordedAt }
            self.recordUserInputTransition(transition, recordedAt: recordedAt)
            return true
        }
    }

    func cancelContextContinuation(id: String) {
        continuationCancellationLock.lock()
        if insertedContinuation?.id == id { insertedContinuation?.cancelled = true }
        continuationCancellationLock.unlock()
    }

    private func commitContinuationEnter(_ id: String, write: () -> Void) -> Bool {
        continuationCancellationLock.lock()
        defer { continuationCancellationLock.unlock() }
        guard insertedContinuation?.id == id, insertedContinuation?.cancelled == false else { return false }
        write()
        return true
    }

    private func finishContinuationSubmission(entered: Bool) {
        continuationCancellationLock.lock()
        let buffered = insertedContinuation?.humanInput ?? []
        insertedContinuation = nil
        continuationCancellationLock.unlock()
        continuationInputBuffer = nil
        if entered {
            manualBoundary = ManualBoundary(startedAt: now(), reason: .manualSubmission)
        } else if buffered.first?.first != 3 {
            send(ArraySlice([3]))
        }
        for event in buffered {
            let transition = inputTracker.record(data: ArraySlice(event))
            recordUserInputTransition(transition, recordedAt: now())
            send(ArraySlice(event))
            draftTypedAt = now()
        }
    }

    /// Uses the same native manual-submit boundary as typed input, without
    /// claiming a second voice command or acknowledging its original intent.
    func submitContextContinuation(_ continuation: AssistantSessionStore.Continuation) -> Bool {
        queue.sync {
            guard isRunning(), continuationInputBuffer == nil, openSubmission == nil,
                  inboxRecoveryBlocker == nil, !inputTracker.hasUnsubmittedInput,
                  pendingCommandKey() == nil, !providerTurnActive(), manualBoundary == nil,
                  let providerSessionID, let appSessionID, let recoveryGeneration, let foregroundGateHandle,
                  let provider = resolvedProvider else { return false }
            let prompt = continuation.prompt
            let payload: [String: Any] = [
                "version": 1, "state": "pending", "submission_id": continuation.id,
                "evidence_source": "relay_terminal_manual_submit", "observed_at": now().timeIntervalSince1970,
                "provider": provider, "provider_session_id": providerSessionID, "app_session_id": appSessionID,
                "recovery_generation": recoveryGeneration, "actor_role": "foreground_pm",
                "foreground_gate_handle": foregroundGateHandle, "continuation_source": continuation.source,
                "prompt_sha256": SHA256.hash(data: Data(prompt.utf8)).map { String(format: "%02x", $0) }.joined(),
            ]
            do {
                let url = URL(fileURLWithPath: paths.manualSubmissions)
                try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys).write(to: url, options: .atomic)
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch { return false }
            continuationInputBuffer = []
            continuationCancellationLock.lock()
            insertedContinuation = (continuation.id, false, [])
            continuationCancellationLock.unlock()
            promptSend(ArraySlice(prompt.utf8)) { [weak self] in
                guard let self else { return }
                self.performOnDeliveryQueue {
                    self.schedule(self.submitDelay, self.queue) { [weak self] in
                        guard let self else { return }
                        let authorized = self.continuationAuthority(continuation.source)
                        guard authorized, self.isRunning(), self.openSubmission == nil,
                              self.inboxRecoveryBlocker == nil, self.pendingCommandKey() == nil,
                              !self.providerTurnActive() else {
                            self.finishContinuationSubmission(entered: false)
                            return
                        }
                        // The actual PTY Return write commits under the cancellation
                        // lock on its transport executor, including the main queue.
                        self.continuationEnterSend({ [weak self] write in
                            self?.commitContinuationEnter(continuation.id, write: write) ?? false
                        }, { [weak self] entered in
                            self?.performOnDeliveryQueue { self?.finishContinuationSubmission(entered: entered) }
                        })
                    }
                }
            }
            return true
        }
    }

    private func recordUserInputTransition(
        _ transition: RelayTerminalInputTracker.Transition,
        recordedAt: Date
    ) {
        guard !hasSubmittedVoicePrompt else { return }
        switch transition {
        case .submitted(let pendingByteCount) where pendingByteCount > 0:
            recordManualSubmissionEvidence(recordedAt: recordedAt)
            let boundary = ManualBoundary(
                startedAt: recordedAt,
                reason: .manualSubmission
            )
            manualBoundary = boundary
            if let key = pendingCommandKey() {
                recordDeliveryEvent(
                    "manual_submit_barrier_started",
                    key: key,
                    fields: ["pending_byte_count": pendingByteCount]
                )
                deferForSafeBoundary(key: key, boundary: boundary)
            }
        case .cleared(let pendingByteCount) where pendingByteCount > 0:
            let boundary = ManualBoundary(
                startedAt: recordedAt,
                reason: .manualDraftCleared
            )
            manualBoundary = boundary
            if let key = pendingCommandKey() {
                recordDeliveryEvent(
                    "manual_clear_barrier_started",
                    key: key,
                    fields: ["pending_byte_count": pendingByteCount]
                )
                deferForSafeBoundary(key: key, boundary: boundary)
            }
        default:
            break
        }
    }

    private var resolvedProvider: String? {
        (provider ?? ProcessInfo.processInfo.environment["RELAY_RUNNER_PROVIDER"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private func recordManualSubmissionEvidence(recordedAt: Date) {
        guard let providerSessionID, !providerSessionID.isEmpty,
              let appSessionID, !appSessionID.isEmpty,
              let recoveryGeneration, !recoveryGeneration.isEmpty,
              let foregroundGateHandle, !foregroundGateHandle.isEmpty else { return }
        guard let resolvedProvider, !resolvedProvider.isEmpty else { return }

        let submissionID = UUID().uuidString.lowercased()
        let payload: [String: Any] = [
            "version": 1,
            "state": "pending",
            "submission_id": submissionID,
            "evidence_source": "relay_terminal_manual_submit",
            "observed_at": recordedAt.timeIntervalSince1970,
            "provider": resolvedProvider,
            "provider_session_id": providerSessionID,
            "app_session_id": appSessionID,
            "recovery_generation": recoveryGeneration,
            "actor_role": "foreground_pm",
            "foreground_gate_handle": foregroundGateHandle,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.sortedKeys]
        ) else { return }
        let url = URL(fileURLWithPath: paths.manualSubmissions)
        do {
            try data.write(to: url, options: .atomic)
            try? fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
            recordDeliveryEvent(
                "manual_submit_boundary_published",
                key: pendingCommandKey(),
                fields: [
                    "manual_submission_id": submissionID,
                    "manual_submit_evidence_source": "relay_terminal_manual_submit",
                ]
            )
        } catch {
            recordDeliveryEvent(
                "manual_submit_boundary_publish_failed",
                key: pendingCommandKey(),
                fields: ["manual_submit_evidence_source": "relay_terminal_manual_submit"]
            )
        }
    }

    @discardableResult
    func claimAndSendIfPossible() -> Bool {
        touchHeartbeat()
        let turnActive = providerTurnActive()
        if providerTurnWasActive, !turnActive { onProviderTurnFinished() }
        providerTurnWasActive = turnActive
        releaseInterruptedProviderTurnsIfIdle()
        let blocker = readInboxRecoveryBlocker()
        if blocker != inboxRecoveryBlocker {
            inboxRecoveryBlocker = blocker
            onInboxRecoveryBlocked(blocker)
        }
        let completedSubmission = completePendingSubmissionIfAcknowledged()
        if let pending = openSubmission, !isRunning() {
            failPendingSubmission(pending, event: "provider_process_terminated")
            return true
        }
        let replayedManualInput = replayBufferedManualInputIfPossible()
        if bufferedManualInput != nil {
            return completedSubmission || replayedManualInput
        }
        if completedSubmission || replayedManualInput {
            return true
        }
        guard isRunning(), openSubmission == nil, blocker == nil, continuationInputBuffer == nil else { return false }
        if deliveryState.isTerminal {
            deliveryState = .idle
        }

        guard let key = pendingCommandKey() else { return false }
        observeQueuedCommand(key)
        if inputTracker.hasUnsubmittedInput {
            if let typedAt = draftTypedAt,
               now().timeIntervalSince(typedAt) < Self.draftSupersedeDelay {
                deferForTerminalDraft(key: key)
            } else {
                clearTerminalDraft(for: key)
            }
            touchPendingCommand()
            return false
        }
        if providerDialogShown,
           peekPendingCommandText()?.trimmingCharacters(in: .whitespacesAndNewlines) != "__INTERRUPT__" {
            deferForProviderTurn(key: key, reason: .providerDialog)
            touchPendingCommand()
            return false
        }
        if let boundary = manualBoundary {
            guard safeBoundaryReached(boundary) || canSteerManualTurn(boundary) else {
                deferForSafeBoundary(key: key, boundary: boundary)
                touchPendingCommand()
                return false
            }
            var fields: [String: Any] = [
                "barrier_elapsed_ms": elapsedMilliseconds(since: boundary.startedAt),
                "deferral_reason": boundary.reason.rawValue,
                "next_drain_decision": "claim_oldest_eligible",
            ]
            fields.merge(providerTurnDiagnosticFields(activeOnly: false)) { current, _ in current }
            recordDeliveryEvent(
                "safe_boundary_verified",
                key: key,
                fields: fields
            )
            manualBoundary = nil
            deliveryState = .queued(key: key, since: queuedAt(for: key))
        }

        let pendingText = peekPendingCommandText()?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if pendingText != "__INTERRUPT__", !interruptedTurnIdentities.isEmpty {
            let activeIdentities = Set(providerTurnRecords().filter {
                ($0["state"] as? String) == "active"
            }.map(Self.providerTurnIdentity))
            if !interruptedTurnIdentities.isDisjoint(with: activeIdentities) {
                deferForProviderTurn(key: key, reason: .providerTurn)
                touchPendingCommand()
                return false
            }
            interruptedTurnIdentities.removeAll()
        }
        let activeTurn = providerTurnActive()
        if activeTurn, pendingText != "__INTERRUPT__" {
            if pendingCommandRequestsProviderPreemption() {
                if !isWaitingForProviderPreemption(key) {
                    send(ArraySlice([3]))
                    noteProviderInterrupt()
                    recordDeliveryEvent("provider_preemption_requested", key: key)
                }
                deferForProviderTurn(key: key, reason: .providerPreemption)
                touchPendingCommand()
                return false
            }
        }
        if case .waitingForSafeBoundary(let deferral) = deliveryState,
           deferral.key == key,
           deferral.reason == .providerTurn || deferral.reason == .providerPreemption
            || deferral.reason == .providerDialog {
            var fields: [String: Any] = [
                "deferral_reason": deferral.reason?.rawValue ?? "provider_turn",
                "next_drain_decision": "claim_oldest_eligible",
            ]
            fields.merge(providerTurnDiagnosticFields(activeOnly: false)) { current, _ in current }
            recordDeliveryEvent(
                "safe_boundary_verified",
                key: key,
                fields: fields
            )
            deliveryState = .queued(key: key, since: deferral.queuedAt)
        }

        var dropAsSuperseded = false
        if pendingText.flatMap(Self.providerInputEvents(for:)) != nil {
            let inboxOwned = Self.metadataIsInboxOwned(
                try? Data(contentsOf: URL(fileURLWithPath: paths.metadata))
            )
            switch commandCurrency(key, inboxOwned: inboxOwned) {
            case .current:
                break
            case .superseded:
                dropAsSuperseded = true
            case .unconfirmed(let listed):
                guard let drop = unconfirmedCommandDecision(key, listed: listed) else {
                    return false
                }
                dropAsSuperseded = drop
            }
        }
        unconfirmedCommand = nil

        guard let command = claimNextCommand() else { return false }
        guard Self.relayCommandKey(from: command.metadata) == key else {
            deliveryState = .terminalFailure(key)
            recordDeliveryEvent("terminal_failure", key: key, fields: ["deferral_reason": "metadata_mismatch"])
            return true
        }
        guard let events = Self.providerInputEvents(for: command.text) else {
            writeClaimedMetadata(command.metadata)
            writeConsumerAcknowledgement(command.metadata)
            deliveryState = .superseded(key)
            recordDeliveryEvent("superseded", key: key, fields: ["deferral_reason": "control"])
            recordDeliveryEvent("claim_published", key: key)
            return true
        }
        guard let first = events.first else { return true }
        if dropAsSuperseded {
            dropSupersededCommand(key, event: "stale_command_dropped")
            return true
        }
        let inboxOwned = Self.metadataIsInboxOwned(command.metadata)
        recordDeliveryEvent("claimed", key: key)
        if activeTurn, pendingText != "__INTERRUPT__" {
            recordDeliveryEvent("provider_steering_requested", key: key)
        }
        if command.text.trimmingCharacters(in: .whitespacesAndNewlines) == "__INTERRUPT__" {
            if providerTurnActive() {
                send(ArraySlice(first))
                noteProviderInterrupt()
            }
            writeClaimedMetadata(command.metadata)
            writeConsumerAcknowledgement(command.metadata)
            recordDeliveryEvent("claim_published", key: key)
            deliveryState = .acknowledged(key)
            return true
        }
        guard events.count > 1 else {
            send(ArraySlice(first))
            recordDeliveryEvent("prompt_write", key: key)
            writeClaimedMetadata(command.metadata)
            // One-event controls do not produce a provider hook turn, so the
            // terminal consumer must acknowledge them to release the inbox.
            writeConsumerAcknowledgement(command.metadata)
            recordDeliveryEvent("claim_published", key: key)
            deliveryState = .acknowledged(key)
            return true
        }
        let steeringProvider = (provider ?? key.provider)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let terminalCommand = Self.metadataIsTerminalCommand(command.metadata)
        // Claude queues Enter during an active turn. Ctrl-X Ctrl-S sends its
        // queued message now; Codex steers on Enter without another key. A
        // command for the CLI waits in its queue, as typed in the terminal.
        let pending = PendingSubmission(
            key: key,
            events: Array(events.dropFirst())
                + (activeTurn && steeringProvider == "claude" && !terminalCommand ? [[24, 19]] : []),
            submittedAt: now(),
            steering: activeTurn,
            terminalCommand: terminalCommand ? (command.text, command.metadata) : nil
        )
        deliveryState = .promptWritten(pending)
        if terminalCommand { onTerminalCommandWillSubmit() }
        promptSend(ArraySlice(first)) { [weak self] in
            guard let self else { return }
            self.performOnDeliveryQueue {
                guard case .promptWritten(let current) = self.deliveryState,
                      current.key == key else { return }
                self.recordDeliveryEvent("prompt_write", key: key)
                // The main queue may be busy presenting UI. Start the delay
                // after the paste write, not when that write was enqueued.
                self.schedule(self.submitDelay, self.queue) { [weak self] in
                    guard let self else { return }
                    guard case .promptWritten(let current) = self.deliveryState,
                          current.key == key else { return }
                    guard self.isRunning() else {
                        self.failPendingSubmission(current, event: "provider_process_terminated")
                        return
                    }
                    self.touchHeartbeat()
                    if self.commandCurrency(key, inboxOwned: inboxOwned) == .superseded {
                        self.send(ArraySlice([21]))
                        self.dropSupersededCommand(key, event: "stale_prompt_cleared")
                        _ = self.replayBufferedManualInputIfPossible()
                        return
                    }
                    self.writeClaimedMetadata(command.metadata)
                    self.recordDeliveryEvent("claim_published", key: key)
                    self.sendPendingSubmissionEvents(current)
                }
            }
        }
        return true
    }

    private func sendPendingSubmissionEvents(_ pending: PendingSubmission, index: Int = 0) {
        guard case .promptWritten(let current) = deliveryState,
              current.key == pending.key,
              current.events.indices.contains(index) else { return }
        let event = current.events[index]
        recordDeliveryEvent(
            "submit_attempt",
            key: current.key,
            fields: ["attempt": 1, "transport_event_index": index]
        )
        transportSend(ArraySlice(event)) { [weak self] in
            guard let self else { return }
            self.performOnDeliveryQueue {
                guard case .promptWritten(let confirmed) = self.deliveryState,
                      confirmed.key == pending.key,
                      confirmed.events.indices.contains(index) else { return }
                self.recordDeliveryEvent(
                    "submit_transport_confirmed",
                    key: confirmed.key,
                    fields: ["attempt": 1, "transport_event_index": index]
                )
                let nextIndex = index + 1
                if confirmed.events.indices.contains(nextIndex) {
                    self.sendPendingSubmissionEvents(confirmed, index: nextIndex)
                    return
                }
                if let command = confirmed.terminalCommand {
                    self.writeConsumerAcknowledgement(command.metadata)
                    self.recordDeliveryEvent("delivery_acknowledged", key: confirmed.key,
                                             fields: ["deferral_reason": "terminal_command"])
                    self.deliveryState = .acknowledged(confirmed.key)
                    self.restoreBufferedManualDraft()
                    self.onTerminalCommandSubmitted(command.text, command.metadata)
                    return
                }
                self.deliveryState = .awaitingAcknowledgement(confirmed)
                self.restoreBufferedManualDraft()
                self.schedule(self.acknowledgementTimeout, self.queue) { [weak self] in
                    self?.handleAcknowledgementTimeout(for: confirmed.key)
                }
            }
        }
    }

    private func performOnDeliveryQueue(_ work: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) == queueIdentity {
            work()
        } else {
            queue.sync {
                work()
            }
        }
    }

    private var openSubmission: PendingSubmission? {
        switch deliveryState {
        case .promptWritten(let pending),
             .awaitingAcknowledgement(let pending),
             .recovering(let pending, _), .blocked(let pending):
            return pending
        default:
            return nil
        }
    }

    private var hasSubmittedVoicePrompt: Bool {
        openSubmission != nil
    }

    var isDeliveryBlocked: Bool {
        var blocked = false
        performOnDeliveryQueue {
            if case .blocked = deliveryState { blocked = true }
        }
        return blocked
    }

    var hasUnsubmittedInput: Bool {
        var pending = false
        performOnDeliveryQueue { pending = inputTracker.hasUnsubmittedInput || manualInputBufferKey != nil || continuationInputBuffer != nil }
        return pending
    }

    /// Human input is held back while a continuation or voice prompt is written.
    var buffersUserInput: Bool {
        continuationCancellationLock.lock()
        let inserted = insertedContinuation != nil
        continuationCancellationLock.unlock()
        if inserted { return true }
        var buffered = false
        performOnDeliveryQueue { buffered = continuationInputBuffer != nil || manualInputBufferKey != nil }
        return buffered
    }

    private var manualInputBufferKey: RelayCommandKey? {
        if let bufferedManualInput {
            return bufferedManualInput.key
        }
        if case .promptWritten(let pending) = deliveryState {
            return pending.key
        }
        return nil
    }

    private func bufferManualInput(_ bytes: [UInt8], key: RelayCommandKey) {
        var buffered = bufferedManualInput ?? BufferedManualInput(key: key)
        buffered.events.append(contentsOf: Self.manualInputSegments(bytes))
        bufferedManualInput = buffered
        recordDeliveryEvent(
            "manual_input_quarantined",
            key: buffered.key,
            fields: [
                "deferral_reason": "voice_submit_delay",
                "pending_byte_count": buffered.pendingByteCount,
            ]
        )
    }

    private static func manualInputSegments(_ bytes: [UInt8]) -> [[UInt8]] {
        guard bytes.contains(where: { $0 == 10 || $0 == 13 }) else {
            return [bytes]
        }
        var segments: [[UInt8]] = []
        var current: [UInt8] = []
        for byte in bytes {
            if byte == 10 || byte == 13 {
                if !current.isEmpty {
                    segments.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                segments.append([byte])
            } else {
                current.append(byte)
            }
        }
        if !current.isEmpty {
            segments.append(current)
        }
        return segments
    }

    private func eventSubmitsManualInput(_ event: [UInt8]) -> Bool {
        var preview = inputTracker
        if case .submitted = preview.record(data: ArraySlice(event)) {
            return true
        }
        return false
    }

    private func restoreBufferedManualDraft() {
        guard var buffered = bufferedManualInput else { return }
        var replayedByteCount = 0
        var replayedEventCount = 0
        while let event = buffered.events.first,
              !eventSubmitsManualInput(event) {
            buffered.events.removeFirst()
            let transition = inputTracker.record(data: ArraySlice(event))
            recordUserInputTransition(transition, recordedAt: now())
            send(ArraySlice(event))
            replayedByteCount += event.count
            replayedEventCount += 1
        }
        bufferedManualInput = buffered.events.isEmpty ? nil : buffered
        guard replayedEventCount > 0 else { return }
        draftTypedAt = now()
        recordDeliveryEvent(
            "manual_draft_restored",
            key: buffered.key,
            fields: [
                "input_event_count": replayedEventCount,
                "pending_byte_count": bufferedManualInput?.pendingByteCount ?? 0,
                "replayed_byte_count": replayedByteCount,
            ]
        )
    }

    @discardableResult
    private func replayBufferedManualInputIfPossible() -> Bool {
        guard isRunning(), var buffered = bufferedManualInput else { return false }
        if !buffered.voiceBoundaryReached {
            let voiceBoundaryReached: Bool
            switch deliveryState {
            case .acknowledged(let key), .superseded(let key):
                voiceBoundaryReached = key == buffered.key && !providerTurnActive()
            default:
                voiceBoundaryReached = false
            }
            guard voiceBoundaryReached else { return false }
            buffered.voiceBoundaryReached = true
            bufferedManualInput = buffered
        }
        if let boundary = manualBoundary {
            guard safeBoundaryReached(boundary) else { return false }
            manualBoundary = nil
        }

        restoreBufferedManualDraft()
        guard var pending = bufferedManualInput,
              let submitEvent = pending.events.first,
              eventSubmitsManualInput(submitEvent) else {
            return true
        }
        pending.events.removeFirst()
        bufferedManualInput = pending.events.isEmpty ? nil : pending
        let transition = inputTracker.record(data: ArraySlice(submitEvent))
        recordUserInputTransition(transition, recordedAt: now())
        send(ArraySlice(submitEvent))
        recordDeliveryEvent(
            "manual_submit_replayed",
            key: pending.key,
            fields: [
                "pending_byte_count": bufferedManualInput?.pendingByteCount ?? 0,
                "replayed_byte_count": submitEvent.count,
            ]
        )
        restoreBufferedManualDraft()
        return true
    }

    private func observeQueuedCommand(_ key: RelayCommandKey) {
        switch deliveryState {
        case .queued(let existing, _) where existing == key:
            return
        case .blockedByDraft(let deferral) where deferral.key == key:
            return
        case .waitingForSafeBoundary(let deferral) where deferral.key == key:
            return
        default:
            let observedAt = pendingCommandModificationDate() ?? now()
            deliveryState = .queued(key: key, since: observedAt)
            recordDeliveryEvent("queued", key: key)
        }
    }

    private func queuedAt(for key: RelayCommandKey) -> Date {
        switch deliveryState {
        case .queued(let existing, let since) where existing == key:
            return since
        case .blockedByDraft(let deferral) where deferral.key == key:
            return deferral.queuedAt
        case .waitingForSafeBoundary(let deferral) where deferral.key == key:
            return deferral.queuedAt
        default:
            return pendingCommandModificationDate() ?? now()
        }
    }

    private func pendingCommandModificationDate() -> Date? {
        let attributes = try? fileManager.attributesOfItem(atPath: paths.command)
        return attributes?[.modificationDate] as? Date
    }

    /// Empties the composer so the voice prompt goes in on its own: Ctrl-K
    /// and Ctrl-U clear the line either side of the cursor in Codex and
    /// Claude, and Backspaces take any earlier lines of a longer draft. The
    /// usual cleared-draft boundary then waits a moment before the prompt.
    private func clearTerminalDraft(for key: RelayCommandKey) {
        let pendingByteCount = inputTracker.pendingByteCount
        send(ArraySlice([11, 21] + Array(repeating: UInt8(127), count: inputTracker.pendingUnitCount)))
        recordDeliveryEvent(
            "terminal_draft_superseded",
            key: key,
            fields: ["pending_byte_count": pendingByteCount]
        )
        let transition = inputTracker.record(data: ArraySlice([21]))
        recordUserInputTransition(transition, recordedAt: now())
    }

    private func deferForTerminalDraft(key: RelayCommandKey) {
        var deferral: Deferral
        if case .blockedByDraft(let existing) = deliveryState, existing.key == key {
            deferral = existing
        } else {
            let barrierStartedAt = now()
            deferral = Deferral(
                key: key,
                queuedAt: queuedAt(for: key),
                barrierStartedAt: barrierStartedAt,
                reason: nil,
                lastDiagnosticAt: .distantPast
            )
        }
        let currentTime = now()
        if currentTime.timeIntervalSince(deferral.lastDiagnosticAt) >= deferralDiagnosticInterval {
            recordDeliveryEvent(
                "deferred_terminal_draft",
                key: key,
                fields: [
                    "barrier_elapsed_ms": deferral.barrierStartedAt.map {
                        elapsedMilliseconds(since: $0)
                    } ?? 0,
                    "elapsed_ms": elapsedMilliseconds(since: deferral.queuedAt),
                    "pending_byte_count": inputTracker.pendingByteCount,
                    "deferral_reason": "terminal_draft",
                    "barrier_owner": "terminal_composer",
                    "next_drain_decision": "wait_exact_safe_boundary",
                ]
            )
            deferral.lastDiagnosticAt = currentTime
        }
        deliveryState = .blockedByDraft(deferral)
    }

    private func deferForSafeBoundary(key: RelayCommandKey, boundary: ManualBoundary) {
        deferForSafeBoundary(
            key: key,
            barrierStartedAt: boundary.startedAt,
            reason: boundary.reason
        )
    }

    private func deferForProviderTurn(key: RelayCommandKey, reason: SafeBoundaryReason) {
        deferForSafeBoundary(
            key: key,
            barrierStartedAt: now(),
            reason: reason
        )
    }

    private func deferForSafeBoundary(
        key: RelayCommandKey,
        barrierStartedAt: Date,
        reason: SafeBoundaryReason
    ) {
        var deferral: Deferral
        if case .waitingForSafeBoundary(let existing) = deliveryState,
           existing.key == key,
           existing.reason == reason {
            deferral = existing
        } else {
            deferral = Deferral(
                key: key,
                queuedAt: queuedAt(for: key),
                barrierStartedAt: barrierStartedAt,
                reason: reason,
                lastDiagnosticAt: .distantPast
            )
        }
        let currentTime = now()
        if currentTime.timeIntervalSince(deferral.lastDiagnosticAt) >= deferralDiagnosticInterval {
            let barrierOwner: String
            switch reason {
            case .manualSubmission, .manualDraftCleared:
                barrierOwner = "manual_input"
            case .providerTurn, .providerPreemption:
                barrierOwner = "provider_turn"
            case .providerDialog:
                barrierOwner = "provider_dialog"
            }
            var fields: [String: Any] = [
                "barrier_elapsed_ms": deferral.barrierStartedAt.map {
                    elapsedMilliseconds(since: $0)
                } ?? 0,
                "barrier_owner": barrierOwner,
                "elapsed_ms": elapsedMilliseconds(since: deferral.queuedAt),
                "pending_byte_count": inputTracker.pendingByteCount,
                "deferral_reason": reason.rawValue,
                "next_drain_decision": "wait_exact_safe_boundary",
            ]
            fields.merge(providerTurnDiagnosticFields(activeOnly: true)) { current, _ in current }
            recordDeliveryEvent(
                "safe_boundary_wait",
                key: key,
                fields: fields
            )
            deferral.lastDiagnosticAt = currentTime
        }
        deliveryState = .waitingForSafeBoundary(deferral)
    }

    private func isWaitingForProviderPreemption(_ key: RelayCommandKey) -> Bool {
        guard case .waitingForSafeBoundary(let deferral) = deliveryState else { return false }
        return deferral.key == key && deferral.reason == .providerPreemption
    }

    private func safeBoundaryReached(_ boundary: ManualBoundary) -> Bool {
        switch boundary.reason {
        case .manualDraftCleared:
            return now().timeIntervalSince(boundary.startedAt) >= clearedDraftSafetyDelay
                && !providerTurnActive()
        case .manualSubmission:
            let records = providerTurnRecords().filter { record in
                let createdAt = (record["created_at"] as? NSNumber)?.doubleValue
                    ?? (record["updated_at"] as? NSNumber)?.doubleValue
                    ?? 0
                return createdAt >= boundary.startedAt.timeIntervalSince1970 - 0.25
                    && (record["origin"] as? String) == "manual"
            }
            guard !records.isEmpty else { return manualSubmitHookSkipped(boundary) }
            return !records.contains {
                ($0["state"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == "active"
            }
        case .providerTurn, .providerPreemption:
            return !providerTurnActive()
        case .providerDialog:
            return !providerDialogShown
        }
    }

    private func canSteerManualTurn(_ boundary: ManualBoundary) -> Bool {
        guard boundary.reason == .manualSubmission else { return false }
        return providerTurnRecords().contains { record in
            let createdAt = (record["created_at"] as? NSNumber)?.doubleValue
                ?? (record["updated_at"] as? NSNumber)?.doubleValue
                ?? 0
            return createdAt >= boundary.startedAt.timeIntervalSince1970 - 0.25
                && (record["origin"] as? String) == "manual"
                && (record["state"] as? String) == "active"
        }
    }

    /// Neither provider runs its UserPromptSubmit hook for local slash
    /// commands (`/model`, `/compact`) or `!` shell mode, so their manual
    /// record never appears. Once the hook could no longer bind the
    /// submission and the terminal is quiet, treat it as a hookless local
    /// command instead of waiting forever.
    private func manualSubmitHookSkipped(_ boundary: ManualBoundary) -> Bool {
        let currentTime = now()
        let quietSince = max(boundary.startedAt, lastProviderOutputAt ?? boundary.startedAt)
        guard currentTime.timeIntervalSince(boundary.startedAt) >= Self.manualSubmitHookTimeout,
              currentTime.timeIntervalSince(quietSince) >= Self.providerIdleInterval,
              !providerTurnActive() else { return false }
        recordDeliveryEvent(
            "manual_submit_hook_timeout",
            key: pendingCommandKey(),
            fields: ["barrier_elapsed_ms": elapsedMilliseconds(since: boundary.startedAt)]
        )
        return true
    }

    private func elapsedMilliseconds(since date: Date) -> Int {
        max(0, Int(now().timeIntervalSince(date) * 1_000))
    }

    func claimNextCommand() -> ClaimedCommand? {
        let commandURL = URL(fileURLWithPath: paths.command)
        let metadataURL = URL(fileURLWithPath: paths.metadata)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice_cmd_claim.\(UUID().uuidString)")
        let tempMetadataURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice_cmd_claim.\(UUID().uuidString).meta")

        do {
            try fileManager.moveItem(at: commandURL, to: tempURL)
        } catch {
            return nil
        }

        var metadataData: Data?
        if fileManager.fileExists(atPath: metadataURL.path),
           (try? fileManager.moveItem(at: metadataURL, to: tempMetadataURL)) != nil {
            metadataData = try? Data(contentsOf: tempMetadataURL)
        }

        let rawText = (try? String(contentsOf: tempURL, encoding: .utf8)) ?? ""
        try? fileManager.removeItem(at: tempURL)
        try? fileManager.removeItem(at: tempMetadataURL)

        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return ClaimedCommand(text: text, metadata: metadataData)
    }

    static func providerInputEvents(for text: String) -> [[UInt8]]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "__INTERRUPT__" {
            return [[3]]
        }
        if trimmed.hasPrefix("__") {
            return nil
        }
        return [Array(trimmed.utf8), [13]]
    }

    private func writeClaimedMetadata(_ metadata: Data?) {
        guard let metadata else { return }
        let claimedURL = URL(fileURLWithPath: paths.claimed)
        try? metadata.write(to: claimedURL, options: .atomic)
    }

    private func writeConsumerAcknowledgement(_ metadata: Data?) {
        guard let metadata else { return }
        let acknowledgementURL = URL(fileURLWithPath: paths.consumerAcknowledgement)
        try? metadata.write(to: acknowledgementURL, options: .atomic)
    }

    private func readInboxRecoveryBlocker() -> InboxRecoveryBlocker? {
        struct State: Decodable { let inbox_recovery_blocker: InboxRecoveryBlocker? }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: paths.commandState)) else { return nil }
        return (try? JSONDecoder().decode(State.self, from: data))?.inbox_recovery_blocker
    }

    func skipUncertainMessage(_ expected: InboxRecoveryBlocker) -> Bool {
        var sent = false
        performOnDeliveryQueue {
            guard isRunning(), openSubmission == nil,
                  readInboxRecoveryBlocker() == expected,
                  let data = try? JSONEncoder().encode(expected),
                  let json = String(data: data, encoding: .utf8) else { return }
            sent = writeBridgeControlLine("__SKIP_UNCERTAIN__:\(json)")
        }
        return sent
    }

    private enum CommandCurrency: Equatable {
        case current
        case superseded
        /// The state file does not list the command yet. `listed` is whether
        /// it carries the inbox's deliverable list at all.
        case unconfirmed(listed: Bool)
    }

    private func readCommandState() -> [String: Any]? {
        let stateURL = URL(fileURLWithPath: paths.commandState)
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// RR-512: the bridge materializes an inbox command only while the inbox
    /// lists it as deliverable, but its state file can briefly trail that
    /// (another write rewrites it before the inbox view is synced back). So
    /// an inbox command the file does not list is unconfirmed, not stale;
    /// only an inbox cancellation supersedes it. Legacy ready-file commands
    /// keep the newest-command rule.
    private func commandCurrency(_ key: RelayCommandKey, inboxOwned: Bool) -> CommandCurrency {
        guard let object = readCommandState() else {
            return inboxOwned ? .unconfirmed(listed: false) : .superseded
        }
        if let stateKey = Self.relayCommandKey(from: object), stateKey == key {
            return .current
        }
        let deliverable = object["deliverable_commands"] as? [[String: Any]]
        if deliverable?.contains(where: { Self.relayCommandKey(from: $0) == key }) == true {
            return .current
        }
        guard inboxOwned else { return .superseded }
        let cancelled = object["cancelled_intent_ids"] as? [String] ?? []
        if let intentID = key.intentID, cancelled.contains(intentID) {
            return .superseded
        }
        return .unconfirmed(listed: deliverable != nil)
    }

    /// The bridge's mark on a command for the CLI itself (`controls.rs`).
    static func metadataIsTerminalCommand(_ data: Data?) -> Bool {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object["terminal_command"] as? Bool == true
    }

    private static func metadataIsInboxOwned(_ data: Data?) -> Bool {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return object["intent_inbox_version"] != nil || object["intent_delivery_id"] != nil
    }

    /// Waits out a trailing state file for an unconfirmed inbox command.
    /// `nil` while waiting; afterwards whether the command must be dropped,
    /// which is only when the synced inbox view no longer lists it.
    private func unconfirmedCommandDecision(_ key: RelayCommandKey, listed: Bool) -> Bool? {
        let since: Date
        if let existing = unconfirmedCommand, existing.key == key {
            since = existing.since
        } else {
            since = now()
            unconfirmedCommand = (key, since)
            recordDeliveryEvent("command_state_unconfirmed", key: key, fields: ["listed": listed])
        }
        guard now().timeIntervalSince(since) >= commandStateSyncGrace else { return nil }
        return listed
    }

    /// RR-512: a dropped voice command is never silent. The trace names the
    /// current command so the bridge shows it within the current turn.
    @discardableResult
    private func publishSupersededNotice(for key: RelayCommandKey) -> Bool {
        var relayCommand: [String: Any] = [:]
        if let state = readCommandState(),
           let current = Self.relayCommandKey(from: state), current != key {
            relayCommand["relay_command_seq"] = current.seq
            relayCommand["relay_command_id"] = current.id
        }
        let payload: [String: Any] = [
            "kind": "reasoning-summary",
            "source": "orchestrator",
            "message": "An earlier voice command was replaced by a newer one, so it was not sent.",
            "relay_command": relayCommand,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return false
        }
        return writeBridgeControlLine("__TRACE__:\(json)")
    }

    private func dropSupersededCommand(_ key: RelayCommandKey, event: String) {
        deliveryState = .superseded(key)
        unconfirmedCommand = nil
        let noticed = publishSupersededNotice(for: key)
        recordDeliveryEvent(event, key: key, fields: ["notice_published": noticed])
    }

    private func pendingCommandRequestsProviderPreemption() -> Bool {
        let metadataURL = URL(fileURLWithPath: paths.metadata)
        return metadataRequestsProviderPreemption(try? Data(contentsOf: metadataURL))
    }

    private func metadataRequestsProviderPreemption(_ data: Data?) -> Bool {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if object["preempt_provider"] as? Bool == true {
            return true
        }
        let disposition = object["work_disposition"] as? [String: Any]
        let scope = (object["cancellation_scope"] as? String)
            ?? (disposition?["cancellation_scope"] as? String)
        if scope == "all_work" {
            return true
        }
        let targetIDs = Set(object["provider_preempt_intent_ids"] as? [String] ?? [])
        guard !targetIDs.isEmpty else { return false }
        let turnsURL = URL(fileURLWithPath: paths.providerTurns)
        guard let turnsData = try? Data(contentsOf: turnsURL),
              let turns = try? JSONSerialization.jsonObject(with: turnsData) as? [String: Any],
              let records = turns["records"] as? [[String: Any]] else {
            return false
        }
        let active = records.filter {
            ($0["state"] as? String) == "active" && recordBelongsToForegroundOwner($0)
        }
        let current = active.max { lhs, rhs in
            let lhsUpdated = (lhs["updated_at"] as? NSNumber)?.doubleValue ?? 0
            let rhsUpdated = (rhs["updated_at"] as? NSNumber)?.doubleValue ?? 0
            return lhsUpdated < rhsUpdated
        }
        return targetIDs.contains(current?["intent_id"] as? String ?? "")
    }

    private func providerTurnActive() -> Bool {
        providerTurnRecords().contains { record in
            (record["state"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == "active"
        }
    }

    private func providerTurnRecords() -> [[String: Any]] {
        let turnsURL = URL(fileURLWithPath: paths.providerTurns)
        guard let data = try? Data(contentsOf: turnsURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["schema_version"] as? NSNumber)?.intValue == 2 else {
            return []
        }
        let records = object["records"] as? [[String: Any]] ?? []
        return records.filter { recordBelongsToForegroundOwner($0) }
    }

    private func recordBelongsToForegroundOwner(_ record: [String: Any]) -> Bool {
        if let providerSessionID, !providerSessionID.isEmpty,
           (record["provider_session_id"] as? String) != providerSessionID {
            return false
        }
        let ownership = [appSessionID, recoveryGeneration, foregroundGateHandle]
        if ownership.allSatisfy({ $0 == nil }) {
            return true
        }
        guard let appSessionID, !appSessionID.isEmpty,
              let recoveryGeneration, !recoveryGeneration.isEmpty,
              let foregroundGateHandle, !foregroundGateHandle.isEmpty else {
            return false
        }
        let actorRole = record["actor_role"] as? String
        return (record["app_session_id"] as? String) == appSessionID
            && (record["recovery_generation"] as? String) == recoveryGeneration
            && (actorRole == "foreground_pm" || actorRole == "foreground_manual")
            && (record["foreground_gate_handle"] as? String) == foregroundGateHandle
    }

    private func providerTurnDiagnosticFields(activeOnly: Bool) -> [String: Any] {
        let records = providerTurnRecords().filter {
            !activeOnly || ($0["state"] as? String) == "active"
        }
        guard let record = records.max(by: { lhs, rhs in
            let lhsUpdated = (lhs["updated_at"] as? NSNumber)?.doubleValue
                ?? (lhs["created_at"] as? NSNumber)?.doubleValue
                ?? 0
            let rhsUpdated = (rhs["updated_at"] as? NSNumber)?.doubleValue
                ?? (rhs["created_at"] as? NSNumber)?.doubleValue
                ?? 0
            return lhsUpdated < rhsUpdated
        }) else { return [:] }
        var fields: [String: Any] = [:]
        let mappings = [
            ("provider", "provider_turn_provider"),
            ("origin", "provider_turn_origin"),
            ("app_session_id", "provider_turn_app_session_id"),
            ("recovery_generation", "provider_turn_recovery_generation"),
            ("actor_role", "provider_turn_actor_role"),
            ("foreground_gate_handle", "provider_turn_gate_handle"),
            ("provider_session_id", "provider_session_id"),
            ("session_id", "provider_native_session_id"),
            ("turn_id", "provider_native_turn_id"),
            ("state", "provider_turn_record_state"),
            ("release_reason", "provider_turn_release_reason"),
            ("manual_submission_id", "manual_submission_id"),
            ("manual_submit_evidence_source", "manual_submit_evidence_source"),
        ]
        for (source, destination) in mappings {
            if let value = record[source] as? String, !value.isEmpty {
                fields[destination] = value
            }
        }
        let createdAt = (record["created_at"] as? NSNumber)?.doubleValue
            ?? (record["updated_at"] as? NSNumber)?.doubleValue
        if let createdAt {
            fields["provider_turn_age_ms"] = max(
                0,
                Int((now().timeIntervalSince1970 - createdAt) * 1_000)
            )
        }
        return fields
    }

    private func releaseActiveProviderTurns(reason: String) {
        guard let providerSessionID, !providerSessionID.isEmpty,
              let appSessionID, !appSessionID.isEmpty,
              let recoveryGeneration, !recoveryGeneration.isEmpty,
              let foregroundGateHandle, !foregroundGateHandle.isEmpty else { return }
        let eventID = [
            "termination",
            appSessionID,
            recoveryGeneration,
            providerSessionID,
            reason,
        ].joined(separator: ":")
        let payload: [String: Any] = [
            "event": "provider_terminated",
            "event_id": eventID,
            "release_reason": reason,
            "provider_session_id": providerSessionID,
            "app_session_id": appSessionID,
            "recovery_generation": recoveryGeneration,
            "actor_role": "foreground_pm",
            "foreground_gate_handle": foregroundGateHandle,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        _ = writeBridgeControlLine("__PROVIDER_TURN_EVENT__:\(json)")
    }

    /// Keep an explicit interrupt separate from ordinary steering. Claude has
    /// no Stop hook for an aborted turn, so release its exact turn once idle.
    private func noteProviderInterrupt() {
        let activeTurns = providerTurnRecords().filter {
            ($0["state"] as? String) == "active"
        }
        interruptedTurnIdentities.formUnion(activeTurns.map(Self.providerTurnIdentity))
        let turns = activeTurns.filter { record in
            ((record["provider"] as? String) ?? resolvedProvider)?.lowercased() == "claude"
        }
        guard !turns.isEmpty else { return }
        pendingInterruptRelease = (UUID().uuidString.lowercased(), now(), turns)
    }

    private func releaseInterruptedProviderTurnsIfIdle() {
        guard let pending = pendingInterruptRelease else { return }
        let quietSince = max(pending.sentAt, lastProviderOutputAt ?? pending.sentAt)
        guard now().timeIntervalSince(quietSince) >= Self.providerIdleInterval else { return }
        pendingInterruptRelease = nil
        guard let providerSessionID, !providerSessionID.isEmpty,
              let appSessionID, !appSessionID.isEmpty,
              let recoveryGeneration, !recoveryGeneration.isEmpty,
              let foregroundGateHandle, !foregroundGateHandle.isEmpty else { return }
        let identityFields = ["provider_session_id", "session_id", "turn_id", "local_turn_seq"]
        let interrupted = Set(pending.turns.map(Self.providerTurnIdentity))
        for record in providerTurnRecords() where
            (record["state"] as? String) == "active"
                && interrupted.contains(Self.providerTurnIdentity(record)) {
            let turn = Self.providerTurnIdentity(record)
            var payload: [String: Any] = [
                "event": "provider_turn_cancelled",
                // One id per interrupt and turn: a later interrupt in the same
                // session must never be deduplicated against this one.
                "event_id": (["interrupt", pending.nonce] + turn).joined(separator: ":"),
                "release_reason": "provider_interrupted",
                "provider": "claude",
                "app_session_id": appSessionID,
                "recovery_generation": recoveryGeneration,
                "actor_role": (record["actor_role"] as? String) ?? "foreground_pm",
                "foreground_gate_handle": foregroundGateHandle,
            ]
            for field in identityFields {
                if let value = record[field] { payload[field] = value }
            }
            guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
                  let json = String(data: data, encoding: .utf8) else { continue }
            _ = writeBridgeControlLine("__PROVIDER_TURN_EVENT__:\(json)")
            recordDeliveryEvent(
                "provider_interrupt_released",
                key: pendingCommandKey(),
                fields: ["release_reason": "provider_interrupted"]
            )
        }
    }

    private static func providerTurnIdentity(_ record: [String: Any]) -> [String] {
        ["provider_session_id", "session_id", "turn_id", "local_turn_seq"].map {
            record[$0].map { "\($0)" } ?? ""
        }
    }

    private func providerTurnState(for key: RelayCommandKey) -> String? {
        for record in providerTurnRecords().reversed() where Self.relayCommandKey(from: record) == key {
            let state = (record["state"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return state?.isEmpty == false ? state : nil
        }
        return nil
    }

    @discardableResult
    private func completePendingSubmissionIfAcknowledged() -> Bool {
        guard let pending = openSubmission,
              let state = providerTurnState(for: pending.key),
              state != "stale" else {
            return false
        }
        if case .recovering = deliveryState {
            recordDeliveryEvent(
                "late_ack_reconciled",
                key: pending.key,
                fields: ["provider_turn_state": state]
            )
        }
        recordDeliveryEvent(
            "provider_acknowledged",
            key: pending.key,
            fields: ["attempt": 1, "provider_turn_state": state]
        )
        recordDeliveryEvent("delivery_acknowledged", key: pending.key)
        onDeliveryBlocked(false)
        deliveryState = .acknowledged(pending.key)
        return true
    }

    private var steeringHoldRecordedKey: RelayCommandKey?

    private func handleAcknowledgementTimeout(for key: RelayCommandKey) {
        touchHeartbeat()
        guard case .awaitingAcknowledgement(let pending) = deliveryState,
              pending.key == key else {
            return
        }
        if completePendingSubmissionIfAcknowledged() {
            return
        }
        guard isRunning() else {
            failPendingSubmission(pending, event: "provider_process_terminated")
            return
        }
        // A steered message is held by the provider until the running turn's
        // current step ends, so a missing hook is not a lost message. Keep
        // waiting while that turn is active; the timeout applies once it ends.
        if pending.steering, providerTurnActive() {
            if steeringHoldRecordedKey != key {
                steeringHoldRecordedKey = key
                recordDeliveryEvent(
                    "steer_held_by_active_turn",
                    key: key,
                    fields: ["elapsed_ms": elapsedMilliseconds(since: pending.submittedAt)]
                )
            }
            schedule(acknowledgementTimeout, queue) { [weak self] in
                self?.handleAcknowledgementTimeout(for: key)
            }
            return
        }
        recordDeliveryEvent(
            "acknowledgement_timeout",
            key: key,
            fields: [
                "attempt": 1,
                "elapsed_ms": elapsedMilliseconds(since: pending.submittedAt),
            ]
        )
        deliveryState = .recovering(pending, since: now())
        recordDeliveryEvent("recovery_started", key: key, fields: ["attempt": 1])
        scheduleRecoveryPoll(for: key)
    }

    private func scheduleRecoveryPoll(for key: RelayCommandKey) {
        schedule(min(max(acknowledgementTimeout, 0.1), 0.5), queue) { [weak self] in
            guard let self,
                  case .recovering(let pending, let since) = self.deliveryState,
                  pending.key == key else { return }
            self.touchHeartbeat()
            if self.completePendingSubmissionIfAcknowledged() {
                return
            }
            guard self.isRunning() else {
                self.failPendingSubmission(pending, event: "provider_process_terminated")
                return
            }
            if self.now().timeIntervalSince(since) >= self.recoveryTimeout {
                self.deliveryState = .blocked(pending)
                self.recordDeliveryEvent("recovery_blocked", key: key)
                self.onDeliveryBlocked(true)
                return
            }
            self.scheduleRecoveryPoll(for: key)
        }
    }

    private func failPendingSubmission(_ pending: PendingSubmission, event: String) {
        guard !isRunning() else {
            deliveryState = .recovering(pending, since: now())
            return
        }
        finalizePendingSubmission(pending, event: event)
    }

    private func finalizePendingSubmission(_ pending: PendingSubmission, event: String) {
        guard openSubmission?.key == pending.key else { return }
        recordDeliveryEvent(event, key: pending.key, fields: ["attempt": 1])
        let published = publishDeliveryFailure(for: pending.key)
        deliveryState = .terminalFailure(pending.key)
        onDeliveryBlocked(false)
        recordDeliveryEvent(
            published ? "delivery_failure_published" : "delivery_failure_publish_failed",
            key: pending.key
        )
    }

    @discardableResult
    private func publishDeliveryFailure(for key: RelayCommandKey) -> Bool {
        var payload: [String: Any] = [
            "text": "The provider session ended before it acknowledged the voice command. The original command can no longer execute; please start a session and try again.",
            "relay_command_seq": key.seq,
            "relay_command_id": key.id,
        ]
        if let provider = key.provider {
            payload["provider"] = provider
        }
        if let intentID = key.intentID {
            payload["intent_id"] = intentID
        }
        return writeOrchestratorReply(payload)
    }

    @discardableResult
    private func writeOrchestratorReply(_ payload: [String: Any]) -> Bool {
        var ownedPayload = payload
        if let appSessionID { ownedPayload["app_session_id"] = appSessionID }
        if let recoveryGeneration { ownedPayload["recovery_generation"] = recoveryGeneration }
        if let foregroundGateHandle {
            ownedPayload["foreground_gate_handle"] = foregroundGateHandle
        }
        ownedPayload["actor_role"] = "foreground_pm"
        guard let data = try? JSONSerialization.data(withJSONObject: ownedPayload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return false
        }
        return writeBridgeControlLine("__ORCHESTRATOR_REPLY__:\(json)")
    }

    @discardableResult
    private func writeBridgeControlLine(_ line: String) -> Bool {
        guard fileManager.fileExists(atPath: paths.voiceInput) else { return false }
        let fd = Darwin.open(paths.voiceInput, O_WRONLY | O_NONBLOCK | O_APPEND)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        let bytes = Array((line + "\n").utf8)
        let written = bytes.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return 0 }
            return Darwin.write(fd, baseAddress, buffer.count)
        }
        return written == bytes.count
    }

    private func peekPendingCommandText() -> String? {
        let commandURL = URL(fileURLWithPath: paths.command)
        return try? String(contentsOf: commandURL, encoding: .utf8)
    }

    private func pendingCommandKey() -> RelayCommandKey? {
        let metadataURL = URL(fileURLWithPath: paths.metadata)
        return Self.relayCommandKey(from: try? Data(contentsOf: metadataURL))
    }

    private func touchPendingCommand() {
        let touchedAt = now()
        for path in [paths.command, paths.metadata] where fileManager.fileExists(atPath: path) {
            try? fileManager.setAttributes([.modificationDate: touchedAt], ofItemAtPath: path)
        }
    }

    private static func relayCommandKey(from data: Data?) -> RelayCommandKey? {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = relayCommandKey(from: object) else {
            return nil
        }
        return key
    }

    private static func relayCommandKey(from object: [String: Any]) -> RelayCommandKey? {
        guard
              let seq = relayCommandSeq(object["relay_command_seq"]),
              let id = object["relay_command_id"] as? String,
              !id.isEmpty else {
            return nil
        }
        let provider = (object["provider"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let intentID = (object["intent_id"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return RelayCommandKey(
            seq: seq,
            id: id,
            provider: provider?.isEmpty == false ? provider : nil,
            intentID: intentID?.isEmpty == false ? intentID : nil
        )
    }

    private static func relayCommandSeq(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private func recordDeliveryEvent(
        _ event: String,
        key: RelayCommandKey?,
        fields: [String: Any] = [:]
    ) {
        deliveryOrder += 1
        var payload: [String: Any] = [
            "event": event,
            "order": deliveryOrder,
            "timestamp": now().timeIntervalSince1970,
        ]
        for (name, value) in fields {
            payload[name] = value
        }
        if let key {
            payload["relay_command_seq"] = key.seq
            payload["relay_command_id"] = key.id
            if let intentID = key.intentID {
                payload["intent_id"] = intentID
            }
        }
        let provider = key?.provider
            ?? ProcessInfo.processInfo.environment["RELAY_RUNNER_PROVIDER"]
        if let provider,
           !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["provider"] = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let lineData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let line = String(data: lineData, encoding: .utf8) else {
            return
        }
        appendBoundedLine(line, to: URL(fileURLWithPath: paths.deliveryEvents), limit: 128)
        if let key {
            recordDurableDeliveryDiagnostic(event, key: key, fields: fields)
        }
        let durableState: String?
        switch event {
        case "claimed", "claim_published", "provider_acknowledged":
            durableState = "claimed"
        case "stale_command_dropped", "stale_prompt_cleared":
            durableState = "superseded"
        case "terminal_failure", "delivery_failure_published",
             "delivery_failure_publish_failed":
            durableState = "delivery_failed"
        default:
            durableState = nil
        }
        if let durableState, let key {
            recordDurableActionState(durableState, key: key)
        }
    }

    private func appendBoundedLine(_ line: String, to url: URL, limit: Int) {
        var lines: [String] = []
        if let existing = try? String(contentsOf: url, encoding: .utf8) {
            lines = existing.split(separator: "\n").map(String.init)
        }
        lines.append(line)
        lines = Array(lines.suffix(max(1, limit)))
        let contents = lines.joined(separator: "\n") + "\n"
        try? contents.write(to: url, atomically: true, encoding: .utf8)
    }

    private func recordDurableActionState(_ state: String, key: RelayCommandKey) {
        let url = URL(fileURLWithPath: paths.actionJournal)
        let directory = url.deletingLastPathComponent()
        try? fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
        )
        try? fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o700))],
            ofItemAtPath: directory.path
        )
        var payload: [String: Any] = [
            "timestamp": now().timeIntervalSince1970,
            "relay_command_seq": key.seq,
            "relay_command_id": key.id,
            "state": state,
        ]
        if let provider = key.provider {
            payload["provider"] = provider
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        appendBoundedLine(line, to: url, limit: 200)
        try? fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: url.path
        )
    }

    private func recordDurableDeliveryDiagnostic(
        _ deliveryState: String,
        key: RelayCommandKey,
        fields: [String: Any]
    ) {
        let allowedFields = Set([
            "attempt",
            "barrier_elapsed_ms",
            "barrier_owner",
            "deferral_reason",
            "elapsed_ms",
            "next_drain_decision",
            "pending_byte_count",
            "provider_turn_state",
            "provider_turn_app_session_id",
            "provider_turn_recovery_generation",
            "provider_turn_actor_role",
            "provider_turn_gate_handle",
            "provider_session_id",
            "provider_native_session_id",
            "provider_native_turn_id",
            "provider_turn_age_ms",
            "provider_turn_origin",
            "provider_turn_provider",
            "provider_turn_record_state",
            "provider_turn_release_reason",
        ])
        let safeFields = fields.filter { allowedFields.contains($0.key) }
        let url = URL(fileURLWithPath: paths.actionJournal)
        let directory = url.deletingLastPathComponent()
        try? fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
        )
        var payload: [String: Any] = [
            "timestamp": now().timeIntervalSince1970,
            "relay_command_seq": key.seq,
            "relay_command_id": key.id,
            "state": "delivery_diagnostic",
            "delivery_state": deliveryState,
        ]
        for (name, value) in safeFields { payload[name] = value }
        if let provider = key.provider { payload["provider"] = provider }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        appendBoundedLine(line, to: url, limit: 200)
        try? fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: url.path
        )
    }

    /// Its reader allows 30 s of silence, and on a live session each touch
    /// cost the idle app about 0.45 ms, so the 200 ms tick refreshes the
    /// heartbeat at most once a second, with one utimes call (RR-449).
    private static let heartbeatTouchInterval: TimeInterval = 1

    private func touchHeartbeat() {
        let touchedAt = now()
        if let heartbeatTouchedAt {
            let elapsed = touchedAt.timeIntervalSince(heartbeatTouchedAt)
            if elapsed >= 0, elapsed < Self.heartbeatTouchInterval { return }
        }
        let seconds = touchedAt.timeIntervalSince1970
        let time = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1e6))
        var times = [time, time]
        if utimes(paths.heartbeat, &times) == 0 {
            heartbeatTouchedAt = touchedAt
        } else {
            _ = fileManager.createFile(atPath: paths.heartbeat, contents: Data())
        }
    }
}

final class EmbeddedAgentDiagnostics {
    static let diagnosticsDirectoryName = "embedded-agent-diagnostics"
    static let manifestFilename = "current-session.json"
    static let schemaVersion = 4
    static let retainedAttemptLimit = 20

    private static var defaultBaseDirectory: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("relay-runner", isDirectory: true)
    }

    private let directoryURL: URL
    private let currentManifestURL: URL
    private let attemptManifestURL: URL
    let eventsURL: URL
    private let attemptID: String
    private let provider: String
    private let workingDirectory: String
    private let routeKind: String
    private let projectIdentity: String?
    private let startedAt: Date
    private let now: () -> Date
    private let queue = DispatchQueue(label: "relay-runner.embedded-agent-diagnostics")
    private var childPID: Int?
    private var state = "starting"
    private var currentStage = "launch_request"
    private var failedStage: String?
    private var endedAt: Date?
    private var rawStatus: Int32?
    private var readyAt: Date?
    private var transcriptMissingRecorded = false
    private var activitySeen = false
    /// How long after readiness an active session may lack its transcript.
    static let transcriptGraceInterval: TimeInterval = 120

    static func diagnosticsDirectoryURL(baseDirectory: URL = defaultBaseDirectory) -> URL {
        baseDirectory.appendingPathComponent(diagnosticsDirectoryName, isDirectory: true)
    }

    static func manifestURL(baseDirectory: URL = defaultBaseDirectory) -> URL {
        diagnosticsDirectoryURL(baseDirectory: baseDirectory)
            .appendingPathComponent(manifestFilename, isDirectory: false)
    }

    static func start(
        provider: String,
        workingDirectory: String,
        baseDirectory: URL = defaultBaseDirectory,
        routeKind: String? = nil,
        projectIdentity: String? = nil,
        now: @escaping () -> Date = Date.init
    ) -> EmbeddedAgentDiagnostics? {
        finalizeInterruptedSessionIfNeeded(baseDirectory: baseDirectory, now: now())
        let resolvedRoute = routeKind.map { ($0, projectIdentity) }
            ?? routeContext(for: workingDirectory)
        let diagnostics = EmbeddedAgentDiagnostics(
            baseDirectory: baseDirectory,
            provider: provider,
            workingDirectory: workingDirectory,
            routeKind: resolvedRoute.0,
            projectIdentity: resolvedRoute.1,
            now: now,
        )
        return diagnostics.prepare() ? diagnostics : nil
    }

    static func finalizeInterruptedSessionIfNeeded(
        baseDirectory: URL = defaultBaseDirectory,
        now: Date = Date()
    ) {
        let currentURL = manifestURL(baseDirectory: baseDirectory)
        guard let data = try? Data(contentsOf: currentURL),
              var payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = payload["state"] as? String,
              !["exited", "provider_early_exit", "setup_failed", "app_requested_stop", "app_relaunch"].contains(state)
        else { return }

        payload["state"] = "app_relaunch"
        payload["current_stage"] = "session_failure"
        payload["ended_at"] = format(now)
        payload["failure_kind"] = "app_relaunch"
        guard let updated = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys]
        ) else { return }
        try? updated.write(to: currentURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: currentURL.path
        )
        if let attemptPath = payload["attempt_manifest_path"] as? String {
            let attemptURL = URL(fileURLWithPath: attemptPath)
            try? updated.write(to: attemptURL, options: .atomic)
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o600))],
                ofItemAtPath: attemptURL.path
            )
        }
    }

    private init(
        baseDirectory: URL,
        provider: String,
        workingDirectory: String,
        routeKind: String,
        projectIdentity: String?,
        now: @escaping () -> Date,
    ) {
        attemptID = UUID().uuidString.lowercased()
        directoryURL = Self.diagnosticsDirectoryURL(baseDirectory: baseDirectory)
        currentManifestURL = Self.manifestURL(baseDirectory: baseDirectory)
        attemptManifestURL = directoryURL
            .appendingPathComponent("\(attemptID).json", isDirectory: false)
        eventsURL = directoryURL
            .appendingPathComponent("\(attemptID).events.jsonl", isDirectory: false)
        self.provider = provider
        self.workingDirectory = workingDirectory
        self.routeKind = routeKind
        self.projectIdentity = projectIdentity
        self.now = now
        self.startedAt = now()
    }

    func markLauncherPrepared(path: String) {
        queue.sync { [self] in
            currentStage = "launcher_prepared"
            appendEvent(stage: currentStage, outcome: "success", fields: ["launcher_path": path])
            try? writeManifest()
        }
    }

    func recordChildPID(_ childPID: Int?) {
        queue.async { [self] in
            self.childPID = childPID
            try? writeManifest()
        }
    }

    func markInteractiveReady() {
        queue.async { [self] in
            state = "ready"
            readyAt = now()
            currentStage = "interactive_provider_readiness"
            appendEvent(
                stage: currentStage,
                outcome: "ready",
                fields: ["controlling_pty": "stable"]
            )
            try? writeManifest()
        }
    }

    /// RR-473: once per attempt, record that an active session has no provider
    /// transcript. Without the transcript the app cannot import history, so
    /// this makes the failure visible without digging.
    func recordTranscriptMissingIfNeeded(expectedPath: String?, exists: Bool, activityObserved: Bool) {
        queue.async { [self] in
            if activityObserved { activitySeen = true }
            guard !transcriptMissingRecorded, !exists, activitySeen, let readyAt,
                  endedAt == nil, now().timeIntervalSince(readyAt) >= Self.transcriptGraceInterval else { return }
            transcriptMissingRecorded = true
            appendEvent(
                stage: "transcript_missing",
                outcome: "not_found",
                fields: [
                    "seconds_since_readiness": Int(now().timeIntervalSince(readyAt)),
                    "expected_transcript_file": expectedPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "none",
                ]
            )
        }
    }

    func markExited(rawStatus: Int32?, beforeInteractiveReadiness: Bool) {
        queue.async { [self] in
            self.rawStatus = rawStatus
            endedAt = now()
            state = beforeInteractiveReadiness ? "provider_early_exit" : "exited"
            failedStage = beforeInteractiveReadiness
                ? "interactive_provider_readiness"
                : nil
            currentStage = beforeInteractiveReadiness ? "session_failure" : "session_end"
            var fields = Self.terminationFields(rawStatus)
            if let failedStage {
                fields["failed_stage"] = failedStage
            }
            appendEvent(
                stage: currentStage,
                outcome: state,
                fields: fields
            )
            try? writeManifest()
        }
    }

    func markLaunchFailed(rawStatus: Int32?) {
        queue.async { [self] in
            self.rawStatus = rawStatus
            endedAt = now()
            state = "setup_failed"
            currentStage = "session_failure"
            appendEvent(
                stage: currentStage,
                outcome: "launcher_exit_before_provider_spawn",
                fields: Self.terminationFields(rawStatus)
            )
            try? writeManifest()
        }
    }

    func markSetupFailed(message: String) {
        queue.async { [self] in
            _ = message
            endedAt = now()
            state = "setup_failed"
            currentStage = "session_failure"
            appendEvent(stage: currentStage, outcome: "setup_failed")
            try? writeManifest()
        }
    }

    func markAppRequestedStop() {
        queue.async { [self] in
            endedAt = now()
            state = "app_requested_stop"
            currentStage = "session_end"
            appendEvent(stage: currentStage, outcome: "app_requested_stop")
            try? writeManifest()
        }
    }

    func flushForTesting() {
        queue.sync {}
    }

    func recordedOutcome(for stage: String) -> String? {
        queue.sync {
            guard let contents = try? String(contentsOf: eventsURL, encoding: .utf8) else {
                return nil
            }
            return contents
                .split(separator: "\n")
                .compactMap { line -> [String: Any]? in
                    guard let data = String(line).data(using: .utf8) else { return nil }
                    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                }
                .last { $0["stage"] as? String == stage }?["outcome"] as? String
        }
    }

    private func prepare() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: ownerOnlyDirectoryAttributes
            )
            try setOwnerOnlyPermissions(at: directoryURL, permissions: 0o700)
            try Data().write(to: eventsURL, options: .atomic)
            try setOwnerOnlyPermissions(at: eventsURL, permissions: 0o600)
            appendEvent(stage: currentStage, outcome: "requested")
            try writeManifest()
            pruneOldAttempts()
            return true
        } catch {
            return false
        }
    }

    private func appendEvent(
        stage: String,
        outcome: String,
        fields: [String: Any] = [:]
    ) {
        var payload: [String: Any] = [
            "timestamp": Self.format(now()),
            "stage": stage,
            "outcome": outcome,
        ]
        for (key, value) in fields {
            payload[key] = value
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return
        }
        var existing = (try? Data(contentsOf: eventsURL)) ?? Data()
        existing.append(data)
        existing.append(0x0a)
        try? existing.write(to: eventsURL, options: .atomic)
        try? setOwnerOnlyPermissions(at: eventsURL, permissions: 0o600)
    }

    private func writeManifest() throws {
        var payload: [String: Any] = [
            "schema_version": Self.schemaVersion,
            "attempt_id": attemptID,
            "provider": provider,
            "configured_workspace_folder": workingDirectory,
            "route_kind": routeKind,
            "started_at": Self.format(startedAt),
            "state": state,
            "current_stage": currentStage,
            "events_path": eventsURL.path,
            "attempt_manifest_path": attemptManifestURL.path,
        ]
        if let childPID {
            payload["child_pid"] = childPID
        }
        if let projectIdentity {
            payload["project_identity"] = projectIdentity
        }
        if let endedAt {
            payload["ended_at"] = Self.format(endedAt)
        }
        if let rawStatus {
            payload["raw_exit_status"] = rawStatus
            for (key, value) in Self.terminationFields(rawStatus) {
                payload[key] = value
            }
        }
        if let failedStage {
            payload["failed_stage"] = failedStage
        }

        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        for url in [currentManifestURL, attemptManifestURL] {
            try data.write(to: url, options: .atomic)
            try setOwnerOnlyPermissions(at: url, permissions: 0o600)
        }
    }

    private static func format(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private static func terminationFields(_ rawStatus: Int32?) -> [String: Any] {
        guard let rawStatus else { return [:] }
        let signalBits = rawStatus & 0x7f
        if signalBits == 0 {
            return ["exit_code": (rawStatus >> 8) & 0xff]
        }
        return ["termination_signal": signalBits]
    }

    private static func routeContext(for workingDirectory: String) -> (String, String?) {
        do {
            switch try ProjectRegistry().classifyDiscoveryRoot(
                at: URL(fileURLWithPath: workingDirectory, isDirectory: true)
            ) {
            case .workspaceRoot(let rootPath, _):
                return ("workspace_root", rootPath.path)
            case .singleProject(let repoPath):
                return ("project", repoPath.path)
            }
        } catch {
            return ("unavailable", nil)
        }
    }

    private func pruneOldAttempts() {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let manifests = files
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != Self.manifestFilename }
            .sorted {
                let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    ?? .distantPast
                let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    ?? .distantPast
                return lhs > rhs
            }
        for manifest in manifests.dropFirst(Self.retainedAttemptLimit) {
            let eventName = manifest.deletingPathExtension().lastPathComponent + ".events.jsonl"
            try? FileManager.default.removeItem(
                at: directoryURL.appendingPathComponent(eventName)
            )
            try? FileManager.default.removeItem(at: manifest)
        }
    }

    private var ownerOnlyDirectoryAttributes: [FileAttributeKey: Any] {
        [.posixPermissions: NSNumber(value: Int16(0o700))]
    }

    private func setOwnerOnlyPermissions(at url: URL, permissions: Int16) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: permissions)],
            ofItemAtPath: url.path
        )
    }
}

final class SwiftTermEmbeddedProcess: EmbeddedTerminalProcess, TerminalViewDelegate, LocalProcessDelegate {
    static func promptBytes(_ bytes: [UInt8], bracketedPaste: Bool) -> [UInt8] {
        guard bracketedPaste else { return bytes }
        return EscapeSequences.bracketedPasteStart + bytes + EscapeSequences.bracketedPasteEnd
    }
    static let defaultReadinessStabilityInterval: TimeInterval = 1.0
    static let defaultReadinessPollInterval: TimeInterval = 0.05

    let terminalView: RelayTerminalView
    lazy var localProcess = LocalProcess(delegate: self)
    var onExit: ((Int32?) -> Void)?
    var onReady: (() -> Void)?
    var onInteractive: (() -> Void)?
    var onTitle: ((String) -> Void)?
    var onAttention: (() -> Void)?
    var onDeliveryBlocked: ((Bool) -> Void)?
    var onInboxRecoveryBlocked: ((InboxRecoveryBlocker?) -> Void)?

    func submitContextContinuation(_ continuation: AssistantSessionStore.Continuation) -> Bool {
        guard interactiveReady, localProcess.running else { return false }
        return voiceDelivery?.submitContextContinuation(continuation) == true
    }

    func cancelContextContinuation(id: String) { voiceDelivery?.cancelContextContinuation(id: id) }

    var hasUnsubmittedInput: Bool { voiceDelivery?.hasUnsubmittedInput == true }

    private let userInputLock = NSLock()
    private var userInputAt: Date?
    var lastUserInputAt: Date? {
        userInputLock.lock(); defer { userInputLock.unlock() }
        return userInputAt
    }

    private var lastOutputAt: Date?
    var terminalSignals: EmbeddedTerminalSignals {
        EmbeddedTerminalSignals(
            promptOnScreen: interactiveReady ? terminalView.providerPromptIsOnScreen : nil,
            lastOutputAt: lastOutputAt
        )
    }

    var promptStyle: RelayPromptLayout.Style? { terminalView.promptStyle }

    func readPromptScreen() -> AgentPromptScreen? {
        interactiveReady && localProcess.running ? terminalView.readPromptScreen() : nil
    }

    /// RR-636: never while voice delivery holds the person's input, when the
    /// keys could land after a prompt it is writing.
    func sendPromptKeys(_ keys: [UInt8]) -> Bool {
        guard interactiveReady, localProcess.running, !keys.isEmpty, !terminalView.inputIsBuffered() else { return false }
        terminalView.sendPromptAnswerKeys(keys)
        return true
    }

    func noteQuestionSkipped() {
        voiceDelivery?.providerDialogShown = false
        // Claude Code ends the turn on Escape without a Stop hook; Codex's
        // own hooks end its turns.
        if promptStyle == .claude { voiceDelivery?.noteDialogInterrupt() }
    }

    func skipUncertainMessage(_ blocker: InboxRecoveryBlocker) -> Bool {
        localProcess.running && voiceDelivery?.skipUncertainMessage(blocker) == true
    }

    func requestDeliveryRecovery() -> Bool {
        guard voiceDelivery?.isDeliveryBlocked == true,
              localProcess.running, let pid = childPID else { return false }
        // Wait for the process-exit callback; do not release uncertain ownership
        // or launch a replacement merely because SIGTERM was sent.
        return kill(pid_t(pid), SIGTERM) == 0
    }
    private var voiceDelivery: RelayVoiceCommandDelivery?

    /// The screen just before a command from the chat or the phone was typed.
    private var commandScreenBefore: [String] = []

    /// Follows a command the chat or the phone sent, since the person cannot
    /// see the terminal it answers in (user, 2026-12-16: "make sure the fix
    /// applies to all"). A picker the chat reads as a card stays open for the
    /// card. Any other panel (`/usage`, `/help`, `/mcp`, `/effort`…) waits for
    /// keys the chat cannot press: once its text stops changing it goes to
    /// the chat's journal, and Esc closes it. Codex prints some answers
    /// (`/status`, `/diff`) only to the screen, so those are copied too.
    /// Claude Code's printed answers come from its session file instead.
    /// Commands typed in the terminal never come here.
    private func followTerminalCommand(_ command: String, journal: String?, previous: String? = nil,
                                       polls: Int = 0, escapes: Int = 0) {
        guard polls < 25, escapes <= 3 else { return }
        // After an Esc, wait long enough that a second one never reaches an
        // empty prompt, where two open Claude Code's rewind menu.
        let delay: TimeInterval = escapes > 0 ? 1.0 : 0.4
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.localProcess.running else { return }
            func again(_ seen: String?) {
                self.followTerminalCommand(command, journal: journal, previous: seen, polls: polls + 1, escapes: escapes)
            }
            guard let style = self.promptStyle, let screen = self.readPromptScreen() else { return again(previous) }
            if self.terminalView.providerPromptIsOnScreen == true {
                // The prompt is back: the command answered, or its panel closed.
                guard escapes == 0, style == .codex,
                      AgentChatCommandOutput.codexScreenCommands.contains(AgentChatCommandOutput.name(command))
                else { return }
                let printed = AgentChatCommandOutput.addedRows(screen.rows, before: self.commandScreenBefore)
                guard let printed, printed == previous else { return again(printed) }
                if let journal { Self.appendCommandOutput(printed, command: command, to: journal) }
                return
            }
            if AgentPrompt.parse(screen, style: style) != nil { return }
            let panel = style == .claude
                ? AgentChatCommandOutput.claudePanel(screen.rows)
                : AgentChatCommandOutput.addedRows(screen.rows, before: self.commandScreenBefore)
            guard let panel else { return again(previous) }
            if escapes == 0 {
                guard panel == previous else { return again(panel) }
                if let journal { Self.appendCommandOutput(panel, command: command, to: journal) }
            }
            self.terminalView.sendPromptAnswerKeys([27])
            self.followTerminalCommand(command, journal: journal, previous: panel, polls: polls + 1, escapes: escapes + 1)
        }
    }

    /// One `command_output` line in the chat journal the completion hook
    /// writes (`rust/relay-rs/src/hook/chat.rs`).
    static func appendCommandOutput(_ text: String, command: String, to path: String) {
        appendJournal(["kind": "command_output", "text": text, "command": command], to: path)
    }

    /// The `user` line the hook writes for a Relay turn, for a command that
    /// starts none. A command that does start one, such as a skill, is filed
    /// by the hook too, and the chat shows the turn once.
    static func appendCommandTurn(_ text: String, metadata: Data?, to path: String) {
        var entry: [String: Any] = ["kind": "user", "text": text, "origin": "relay"]
        let claim = metadata.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        for field in ["relay_command_seq", "relay_command_id", "input_source", "device_id"] {
            if let value = claim[field] { entry[field] = value }
        }
        appendJournal(entry, to: path)
    }

    private static func appendJournal(_ fields: [String: Any], to path: String) {
        var entry = fields
        entry["at"] = Date().timeIntervalSince1970
        guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }
    private var usesAppOwnedInput = false
    private var appOwnedInputGeneration = 0
    private var appOwnedWriteInFlight = false
    private var appOwnedInputChannel: DispatchIO?
    private var appOwnedWrites: [(
        bytes: [UInt8],
        commit: RelayVoiceCommandDelivery.ContinuationCommit?,
        completion: (Bool) -> Void
    )] = []
    private var sessionEventPath: String?
    private var readinessScheduled = false
    private var interactiveReady = false
    /// Claude can open first-run screens (folder trust, onboarding, bypass
    /// disclaimer) in raw mode, which look like a ready prompt. Its Relay
    /// SessionStart hook records `provider_session_start` once they are done.
    private var awaitsProviderSessionStart = false
    private var stableTerminalSince: UInt64?
    /// Tracks the provider holding a stable raw terminal on its own, before
    /// Claude's SessionStart has been recorded.
    private var interactiveTerminalSince: UInt64?
    private var interfaceShown = false
    private let readinessStabilityInterval: TimeInterval
    private let readinessPollInterval: TimeInterval
    private let voiceDeliveryPaths: RelayVoiceCommandDelivery.Paths
    private let voiceDeliveryAcknowledgementTimeout: TimeInterval

    init(
        readinessStabilityInterval: TimeInterval =
            SwiftTermEmbeddedProcess.defaultReadinessStabilityInterval,
        readinessPollInterval: TimeInterval =
            SwiftTermEmbeddedProcess.defaultReadinessPollInterval,
        voiceDeliveryPaths: RelayVoiceCommandDelivery.Paths = .init(),
        voiceDeliveryAcknowledgementTimeout: TimeInterval = 2.0
    ) {
        self.readinessStabilityInterval = max(0, readinessStabilityInterval)
        self.readinessPollInterval = max(0.01, readinessPollInterval)
        self.voiceDeliveryPaths = voiceDeliveryPaths
        self.voiceDeliveryAcknowledgementTimeout = max(0.01, voiceDeliveryAcknowledgementTimeout)
        terminalView = RelayTerminalView(frame: .zero)
        terminalView.terminalDelegate = self
        terminalView.wantsLayer = true
        terminalView.font = AppTypography.terminalGridFont(
            size: RelayTerminalView.baseFontSize,
            weight: .regular
        )

        // Clear, so the glass panel drawn behind the terminal shows through
        // and the padded inset is seamless.
        let background = NSColor.clear
        terminalView.nativeBackgroundColor = background
        terminalView.nativeForegroundColor = NSColor(srgbRed: 218 / 255, green: 225 / 255, blue: 234 / 255, alpha: 1)
        terminalView.caretColor = .controlAccentColor
        terminalView.layer?.backgroundColor = background.cgColor
        terminalView.changeScrollback(RelayTerminalView.scrollbackLines)
        let terminal = terminalView.getTerminal()
        terminal.setCursorStyle(.steadyBlock)
        terminal.registerOscHandler(code: 777) { [weak self] data in
            guard let notification = RelayTerminalAttention.parseOSC777(data) else { return }
            self?.attention(notification)
        }
        terminal.registerOscHandler(code: 9) { [weak self] data in
            switch RelayTerminalAttention.parseOSC9(data) {
            case .progress(let report)?:
                guard let self else { return }
                self.terminalView.progressReport(source: self.terminalView.getTerminal(), report: report)
            case .notification(let notification)?:
                self?.attention(notification)
            case nil:
                break
            }
        }
    }

    var view: NSView { terminalView }
    var isRunning: Bool { localProcess.running }
    var hasStableInteractiveTerminal: Bool {
        let descriptor = localProcess.childfd
        let pid = localProcess.shellPid
        guard localProcess.running,
              descriptor >= 0,
              pid > 0,
              isatty(descriptor) == 1,
              Darwin.kill(pid, 0) == 0 || errno == EPERM else {
            return false
        }

        let foregroundProcessGroup = tcgetpgrp(descriptor)
        let providerProcessGroup = getpgid(pid)
        guard foregroundProcessGroup > 0,
              providerProcessGroup > 0,
              providerProcessGroup == foregroundProcessGroup else {
            return false
        }

        var attributes = termios()
        guard tcgetattr(descriptor, &attributes) == 0 else { return false }
        return attributes.c_lflag & tcflag_t(ICANON) == 0
    }
    var hasFocus: Bool { terminalView.hasFocus }
    var childPID: Int? {
        let pid = Int(localProcess.shellPid)
        return pid > 0 ? pid : nil
    }

    func start(_ launch: ProcessManager.PreparedSessionLaunch) throws {
        voiceDelivery?.stop()
        voiceDelivery = nil
        usesAppOwnedInput = launch.voiceDelivery == .appOwned
        terminalView.sendsShiftSelectionKeys = launch.target != .codex
        terminalView.promptStyle = launch.target == .codex ? .codex : .claude
        terminalView.inputIsBuffered = { [weak self] in self?.voiceDelivery?.buffersUserInput == true }
        appOwnedInputGeneration += 1
        appOwnedInputChannel?.close(flags: .stop)
        appOwnedInputChannel = nil
        appOwnedWriteInFlight = false
        appOwnedWrites.removeAll()
        readinessScheduled = false
        interactiveReady = false
        stableTerminalSince = nil
        interactiveTerminalSince = nil
        interfaceShown = false
        sessionEventPath = launch.sessionEventPath
        awaitsProviderSessionStart = launch.target == .claude && launch.voiceDelivery == .appOwned
        terminalView.deferFocusReports(launch.voiceDelivery == .appOwned)
        localProcess.startProcess(
            executable: launch.executable,
            args: launch.arguments,
            environment: Self.terminalEnvironment(correlationID: launch.diagnosticsCorrelationID),
            currentDirectory: launch.workingDirectory
        )
        guard localProcess.running else { throw EmbeddedTerminalProcessError.couldNotStart }
        if launch.voiceDelivery == .appOwned {
            appOwnedInputChannel = DispatchIO(type: .stream, fileDescriptor: localProcess.childfd,
                                             queue: .global(qos: .userInitiated)) { _ in }
            let transportSend: RelayVoiceCommandDelivery.TransportSend = { [weak self] data, confirmation in
                let bytes = Array(data)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.localProcess.running else { return }
                    self.writeAppOwnedInput(bytes, confirmation: confirmation)
                }
            }
            // RR-394: each session claims only from its own spool and writes
            // only to this PTY, so concurrent sessions never cross-claim.
            let delivery = RelayVoiceCommandDelivery(
                paths: launch.spool.isLegacy
                    ? voiceDeliveryPaths
                    : launch.spool.deliveryPaths(sharing: voiceDeliveryPaths),
                send: { data in
                    transportSend(data) {}
                },
                transportSend: transportSend,
                promptSend: { [weak self] data, confirmation in
                    let bytes = Array(data)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.localProcess.running else { return }
                        // Match native terminal paste semantics for both providers.
                        // Keep Return outside the paste so it submits the composer.
                        let framed = Self.promptBytes(
                            bytes,
                            bracketedPaste: self.terminalView.getTerminal().bracketedPasteMode
                        )
                        self.terminalView.deferFocusReports(true)
                        self.writeAppOwnedInput(framed, confirmation: confirmation)
                    }
                },
                acknowledgementTimeout: voiceDeliveryAcknowledgementTimeout,
                onDeliveryBlocked: { [weak self] blocked in
                    self?.onDeliveryBlocked?(blocked)
                },
                onInboxRecoveryBlocked: { [weak self] blocker in
                    self?.onInboxRecoveryBlocked?(blocker)
                },
                onProviderTurnFinished: { [weak self] in
                    self?.onAttention?()
                },
                onTerminalCommandSubmitted: { [weak self, journal = launch.spool.chatJournal] command, metadata in
                    // A built-in command starts no turn, so no hook files it:
                    // the chat files it here, as the hook files a turn.
                    if let journal { Self.appendCommandTurn(command, metadata: metadata, to: journal) }
                    DispatchQueue.main.async { [weak self] in
                        self?.followTerminalCommand(command, journal: journal)
                    }
                },
                onTerminalCommandWillSubmit: { [weak self] in
                    // Queued ahead of the command's own write to the terminal.
                    DispatchQueue.main.async { [weak self] in
                        self?.commandScreenBefore = self?.readPromptScreen()?.rows ?? []
                    }
                },
                isRunning: { [weak self] in
                    self?.localProcess.running == true
                },
                providerSessionID: launch.providerSessionID,
                provider: launch.target.providerMetadataValue,
                appSessionID: launch.appSessionID,
                recoveryGeneration: launch.recoveryGeneration,
                foregroundGateHandle: launch.foregroundGateHandle,
                continuationEnterSend: { [weak self] commit, completion in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.localProcess.running else { completion(false); return }
                        self.commitContextContinuationReturn(commit, completion: completion)
                    }
                }
            )
            voiceDelivery = delivery
        }
    }

    func focus() {
        terminalView.window?.makeFirstResponder(terminalView)
    }

    func commitContextContinuationReturn(
        _ commit: @escaping RelayVoiceCommandDelivery.ContinuationCommit,
        completion: @escaping (Bool) -> Void
    ) {
        enqueueAppOwnedInput([13], commit: commit, completion: completion)
    }

    private func writeAppOwnedInput(_ bytes: [UInt8], confirmation: @escaping () -> Void) {
        enqueueAppOwnedInput(bytes) { written in
            if written { confirmation() }
        }
    }

    private func enqueueAppOwnedInput(
        _ bytes: [UInt8],
        commit: RelayVoiceCommandDelivery.ContinuationCommit? = nil,
        completion: @escaping (Bool) -> Void
    ) {
        guard localProcess.running else { completion(false); return }
        guard !bytes.isEmpty else { completion(true); return }
        appOwnedWrites.append((bytes, commit, completion))
        drainAppOwnedInput()
    }

    private func drainAppOwnedInput() {
        guard !appOwnedWriteInFlight, !appOwnedWrites.isEmpty, localProcess.running else { return }
        let (bytes, commit, completion) = appOwnedWrites.removeFirst()
        let descriptor = localProcess.childfd
        let pid = localProcess.shellPid
        let generation = appOwnedInputGeneration
        guard descriptor >= 0 else { completion(false); return }
        appOwnedWriteInFlight = true
        let finish: (Bool) -> Void = { [weak self] written in
            guard let self, self.appOwnedInputGeneration == generation else { return }
            self.appOwnedWriteInFlight = false
            guard written, self.localProcess.running,
                  self.localProcess.childfd == descriptor, self.localProcess.shellPid == pid else {
                self.appOwnedWrites.removeAll()
                completion(false)
                return
            }
            // Resume focus reporting only after the owned boundary reaches the PTY.
            if self.interactiveReady, bytes == [13] || bytes == [3] || bytes == [21] {
                self.terminalView.deferFocusReports(false)
            }
            completion(true)
            self.drainAppOwnedInput()
        }
        if let commit {
            var written = false
            let permitted = commit {
                // This one-byte write must happen before the cancellation lock
                // releases. Never block the UI or schedule Return after permission.
                let flags = fcntl(descriptor, F_GETFL)
                guard bytes == [13], flags >= 0, flags & O_NONBLOCK != 0 else { return }
                written = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) == 1 }
            }
            finish(permitted && written)
        } else {
            guard let channel = appOwnedInputChannel else { finish(false); return }
            bytes.withUnsafeBytes { pointer in
                let data = DispatchData(bytes: pointer)
                // The convenience write's completion waits for SwiftTerm's
                // shared reader to close. A retained channel reports each
                // completed write while that reader remains open.
                channel.write(offset: 0, data: data,
                              queue: .global(qos: .userInitiated)) { done, _, error in
                    guard done else { return }
                    DispatchQueue.main.async { finish(error == 0) }
                }
            }
        }
    }

    func terminate() {
        readinessScheduled = false
        stableTerminalSince = nil
        interactiveTerminalSince = nil
        voiceDelivery?.providerProcessTerminated(releaseReason: "app_teardown")
        voiceDelivery = nil
        appOwnedInputGeneration += 1
        appOwnedInputChannel?.close(flags: .stop)
        appOwnedInputChannel = nil
        appOwnedWrites.removeAll()
        appOwnedWriteInFlight = false
        let stoppedChild = localProcess.running ? childPID : nil
        localProcess.terminate()
        if let stoppedChild {
            AssistantManagedProviderProcess.reapExplicitlyStoppedChild(stoppedChild)
        }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if interactiveReady, !terminalView.isSendingTerminalResponse, !data.isEmpty {
            userInputLock.lock(); userInputAt = Date(); userInputLock.unlock()
        }
        if interactiveReady,
           !terminalView.isSendingTerminalResponse,
           !terminalView.isSendingNavigationShortcut,
           voiceDelivery?.recordUserInput(data) == false {
            return
        }
        if usesAppOwnedInput {
            writeAppOwnedInput(Array(data)) {}
        } else {
            localProcess.send(data: data)
        }
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        terminalView.clearPromptSelection()
        guard localProcess.running else { return }
        var size = getWindowSize()
        _ = PseudoTerminalHelpers.setWinSize(
            masterPtyDescriptor: localProcess.childfd,
            windowSize: &size
        )
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        onTitle?(title)
    }

    func bell(source: TerminalView) {
        attention(RelayTerminalAttention.Notification(
            title: "Relay session",
            body: "The session needs your attention."
        ))
    }

    private var attentionLimiter = RelayTerminalAttention.RateLimiter()

    private func attention(_ notification: RelayTerminalAttention.Notification) {
        onAttention?()
        let window = terminalView.window
        let focused = window?.isVisible == true && window?.isKeyWindow == true
        if focused {
            terminalView.flashBell()
        } else if attentionLimiter.allows(now: Date()) {
            RelayTerminalAttention.post(notification)
        }
    }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    func dataReceived(slice: ArraySlice<UInt8>) {
        if !slice.isEmpty {
            voiceDelivery?.noteProviderOutput()
            lastOutputAt = Date()
        }
        terminalView.feed(byteArray: slice)
        terminalView.providerOutputDidArrive()
        considerInteractiveReadiness(after: slice)
        scheduleDialogRefresh()
    }

    private var dialogRefreshPending = false

    /// Reads, at most four times a second while output arrives, whether a
    /// prompt the chat recognises (a question, approval, picker or panel)
    /// has replaced the provider's prompt box. Only a screen read as one
    /// holds messages; an unreadable screen never does.
    private func scheduleDialogRefresh() {
        guard voiceDelivery != nil, !dialogRefreshPending else { return }
        dialogRefreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.dialogRefreshPending = false
            var shown = false
            if self.interactiveReady, self.localProcess.running,
               self.terminalView.providerPromptIsOnScreen == false,
               let style = self.promptStyle, let screen = self.terminalView.readPromptScreen() {
                shown = AgentPrompt.parse(screen, style: style) != nil
            }
            self.voiceDelivery?.providerDialogShown = shown
        }
    }

    func getWindowSize() -> winsize {
        let scale = terminalView.window?.backingScaleFactor ?? 2
        let pixels = { (points: CGFloat) in UInt16(clamping: Int((points * scale).rounded(.down))) }
        return winsize(
            ws_row: UInt16(max(1, terminalView.getTerminal().rows)),
            ws_col: UInt16(max(1, terminalView.getTerminal().cols)),
            ws_xpixel: pixels(terminalView.bounds.width),
            ws_ypixel: pixels(terminalView.bounds.height)
        )
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        readinessScheduled = false
        stableTerminalSince = nil
        interactiveTerminalSince = nil
        voiceDelivery?.providerProcessTerminated()
        voiceDelivery = nil
        onExit?(exitCode)
    }

    private func considerInteractiveReadiness(after output: ArraySlice<UInt8>) {
        // Login can use a canonical terminal (for a pasted browser code). Show
        // it immediately, without allowing voice delivery before provider_spawn.
        if !output.isEmpty, !interfaceShown, localProcess.running,
           let sessionEventPath,
           let events = try? String(contentsOfFile: sessionEventPath, encoding: .utf8),
           events.contains(#""stage":"provider_login""#)
                || events.contains(#""stage": "provider_login""#) {
            interfaceShown = true
            onInteractive?()
        }
        guard !output.isEmpty,
              !readinessScheduled,
              !interactiveReady,
              localProcess.running,
              let sessionEventPath,
              let events = try? String(contentsOfFile: sessionEventPath, encoding: .utf8),
              events.contains(#""stage": "provider_spawn""#)
                || events.contains(#""stage":"provider_spawn""#)
        else { return }

        readinessScheduled = true
        observeInteractiveReadiness()
    }

    private func observeInteractiveReadiness() {
        guard readinessScheduled,
              !interactiveReady,
              localProcess.running else { return }

        let now = DispatchTime.now().uptimeNanoseconds
        let interactive = hasStableInteractiveTerminal
        if interactive {
            let interactiveSince = interactiveTerminalSince ?? now
            interactiveTerminalSince = interactiveSince
            if !interfaceShown,
               Double(now - interactiveSince) / 1_000_000_000 >= readinessStabilityInterval {
                interfaceShown = true
                onInteractive?()
            }
        } else {
            interactiveTerminalSince = nil
        }
        if interactive && providerSessionStarted {
            let stableSince = stableTerminalSince ?? now
            self.stableTerminalSince = stableSince
            let stableDuration = Double(now - stableSince) / 1_000_000_000
            if stableDuration >= readinessStabilityInterval {
                readinessScheduled = false
                interactiveReady = true
                terminalView.deferFocusReports(false)
                // App-owned commands must not enter the PTY while its child is
                // still the bridge/bootstrap launcher. The foreground raw TTY
                // is the provider-owned handoff boundary.
                voiceDelivery?.start()
                onReady?()
                return
            }
        } else {
            stableTerminalSince = nil
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + readinessPollInterval) { [weak self] in
            self?.observeInteractiveReadiness()
        }
    }

    private var providerSessionStarted: Bool {
        guard awaitsProviderSessionStart else { return true }
        guard let sessionEventPath,
              let events = try? String(contentsOfFile: sessionEventPath, encoding: .utf8)
        else { return false }
        return events.contains(#""stage": "provider_session_start""#)
            || events.contains(#""stage":"provider_session_start""#)
    }

    private static func terminalEnvironment(correlationID: String) -> [String] {
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["RELAY_APP_SESSION_ID"] = RelayDiagnostics.shared.appSessionID
        environment["RELAY_CORRELATION_ID"] = correlationID
        return environment.map { "\($0.key)=\($0.value)" }
    }
}

final class EmbeddedTerminalHostNSView: NSView {
    /// Breathing room between the grid and the panel edge (Ghostty-style
    /// window padding); the panel fill shows through.
    static let terminalInset = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    /// Concentric with the panel: its corner radius less the inset, so
    /// scrolled text is cut on a curve that follows the panel's corner.
    static let terminalCornerRadius = BoardDarkSurfaceStyle.columnCornerRadius - terminalInset.top

    private weak var installedView: NSView?

    override func mouseDown(with event: NSEvent) {
        // Clicks in the padding still focus the terminal.
        if let installedView {
            window?.makeFirstResponder(installedView)
        } else {
            super.mouseDown(with: event)
        }
    }

    /// RR-556: false while the chat covers the terminal, which then never
    /// takes the keyboard for itself.
    var takesFocus = true

    /// RR-632: true in the chat's split, where the terminal shows output only.
    var hidesInput = false {
        didSet {
            guard hidesInput != oldValue else { return }
            (installedView as? RelayTerminalView)?.hidesInputChrome = hidesInput
            needsLayout = true
        }
    }

    /// RR-632: holds the terminal and cuts off the rows of the CLI's own
    /// input while output only shows. The terminal keeps its full frame, so
    /// hiding them never resizes the PTY or makes the CLI redraw.
    private let clipView: NSView = {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.cornerRadius = EmbeddedTerminalHostNSView.terminalCornerRadius
        view.layer?.cornerCurve = .continuous
        return view
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipView.clipsToBounds = true
        addSubview(clipView)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        clipView.clipsToBounds = true
        addSubview(clipView)
    }

    func install(_ terminalView: NSView?) {
        guard installedView !== terminalView else { return }
        if let previous = installedView as? RelayTerminalView {
            previous.onInputChromeChange = nil
            previous.hidesInputChrome = false
        }
        installedView?.removeFromSuperview()
        installedView = terminalView
        guard let terminalView else { return }

        terminalView.translatesAutoresizingMaskIntoConstraints = true
        clipView.addSubview(terminalView)
        if let relayView = terminalView as? RelayTerminalView {
            relayView.onInputChromeChange = { [weak self] in self?.needsLayout = true }
            relayView.hidesInputChrome = hidesInput
        }
        terminalView.wantsLayer = true
        terminalView.layer?.cornerRadius = Self.terminalCornerRadius
        terminalView.layer?.cornerCurve = .continuous
        terminalView.layer?.masksToBounds = true
        needsLayout = true
        DispatchQueue.main.async { [weak self, weak terminalView] in
            guard let self, let terminalView, self.takesFocus, self.window?.isKeyWindow == true else { return }
            self.window?.makeFirstResponder(terminalView)
        }
    }

    override func layout() {
        super.layout()
        guard let installedView else {
            clipView.frame = bounds
            return
        }
        let cell = (installedView as? TerminalView).flatMap(Self.cellSize(of:))
        let frame = Self.terminalFrame(in: bounds, cellSize: cell)
        let hidden = hidesInput ? min(frame.height, (installedView as? RelayTerminalView)?.hiddenInputHeight ?? 0) : 0
        let clip = Self.clipFrame(terminalFrame: frame, hiddenHeight: hidden)
        clipView.frame = clip
        installedView.frame = frame.offsetBy(dx: -clip.minX, dy: -clip.minY)
    }

    /// RR-632: the part of the terminal's frame left showing once the bottom
    /// `hiddenHeight` is cut off; the whole frame when nothing is hidden.
    static func clipFrame(terminalFrame frame: CGRect, hiddenHeight: CGFloat) -> CGRect {
        let hidden = max(0, min(frame.height, hiddenHeight))
        // Unflipped: the bottom rows are the low y values.
        return CGRect(x: frame.minX, y: frame.minY + hidden, width: frame.width, height: frame.height - hidden)
    }

    /// The grid inside the inset, trimmed to whole cells and centred across,
    /// so its rounded corners fall on the text rather than on the sliver of
    /// background a partial column or row would leave.
    static func terminalFrame(in bounds: CGRect, cellSize: CGSize?) -> CGRect {
        let inset = terminalInset
        let available = CGRect(
            x: bounds.minX + inset.left,
            y: bounds.minY + inset.bottom,
            width: max(0, bounds.width - inset.left - inset.right),
            height: max(0, bounds.height - inset.top - inset.bottom)
        )
        guard let cellSize, cellSize.width > 0, cellSize.height > 0 else { return available }
        let width = max(cellSize.width, (available.width / cellSize.width).rounded(.down) * cellSize.width)
        let height = max(cellSize.height, (available.height / cellSize.height).rounded(.down) * cellSize.height)
        // Unflipped: keep the grid against the top inset.
        return CGRect(
            x: available.minX + max(0, available.width - width) / 2,
            y: available.maxY - height,
            width: width,
            height: height
        )
    }

    private static func cellSize(of terminalView: TerminalView) -> CGSize? {
        let terminal = terminalView.getTerminal()
        guard terminal.cols > 0, terminal.rows > 0 else { return nil }
        let optimal = terminalView.getOptimalFrameSize()
        return CGSize(width: optimal.width / CGFloat(terminal.cols), height: optimal.height / CGFloat(terminal.rows))
    }

    /// Whether `view` is the terminal this host shows.
    func hosts(_ view: NSView) -> Bool { view.superview === clipView }

    func detach() {
        if let relayView = installedView as? RelayTerminalView, relayView.superview === clipView {
            relayView.onInputChromeChange = nil
            relayView.hidesInputChrome = false
        }
        if installedView?.superview === clipView {
            installedView?.removeFromSuperview()
        }
        installedView = nil
    }
}

private struct EmbeddedTerminalRepresentable: NSViewRepresentable {
    @Bindable var session: EmbeddedTerminalSession
    var takesFocus = true
    var hidesInput = false
    var shown = true

    func makeNSView(context: Context) -> EmbeddedTerminalHostNSView {
        let host = EmbeddedTerminalHostNSView()
        host.takesFocus = takesFocus
        host.hidesInput = hidesInput
        host.isHidden = !shown
        host.install(session.hostedView)
        return host
    }

    func updateNSView(_ nsView: EmbeddedTerminalHostNSView, context: Context) {
        _ = session.presentationRevision
        nsView.takesFocus = takesFocus
        nsView.hidesInput = hidesInput
        if nsView.isHidden == shown { nsView.isHidden = !shown }
        nsView.install(session.hostedView)
    }

    static func dismantleNSView(_ nsView: EmbeddedTerminalHostNSView, coordinator: ()) {
        nsView.detach()
    }
}

struct EmbeddedTerminalTab: View {
    @Bindable var session: EmbeddedTerminalSession
    let recoverDelivery: () -> Void
    /// The same Start/End control as the Done column, under the empty state.
    var sessionControl: ProgramSessionControl? = nil
    /// RR-556: false while the chat covers the terminal.
    var takesFocus = true
    /// RR-632: true in the chat's split, which shows the terminal's output only.
    var hidesInput = false
    /// False while the panel draws the empty state itself, over its whole surface.
    var showsEmptyState = true
    @Environment(\.agentTerminalShown) private var shown
    @State private var confirmsRecovery = false
    @State private var confirmedInboxBlocker: InboxRecoveryBlocker?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            // Banners animate inside their own stack so the terminal below is
            // resized once instead of on every frame of the transition.
            VStack(spacing: 0) {
                if let blocker = session.inboxRecoveryBlocker, session.isEmbeddedProcessRunning {
                    let message = session.deliveryRecoveryMessage ?? "Message \(blocker.command_seq) has an uncertain outcome and is blocking the queue. Skip it to continue; check its outcome before repeating it."
                    HStack {
                        RelaySwap(message, style: .text, alignment: .leading) { message in
                            Text(message)
                                .font(AppTypography.font(.status))
                        }
                        Button("Skip uncertain message") { confirmedInboxBlocker = blocker }
                    }
                    .padding(14)
                    .background(Color.orange.opacity(0.12))
                    .graphicalAlert(
                        "Skip the uncertain message?",
                        isPresented: Binding(
                            get: { confirmedInboxBlocker != nil },
                            set: { if !$0 { confirmedInboxBlocker = nil } }
                        ),
                        message: "This skips only message \(confirmedInboxBlocker?.command_seq ?? blocker.command_seq). It does not undo any work already performed. Later messages and worker runs are preserved; the uncertain message is not replayed and the session is not restarted.",
                        actions: [GraphicalDialogAction("Skip message", role: .destructive) { [confirmedInboxBlocker] in
                            if let expected = confirmedInboxBlocker { session.skipUncertainMessage(expected) }
                        }]
                    )
                    .transition(.relayElement)
                }
                if session.deliveryBlocked {
                    let message = session.deliveryRecoveryMessage ?? "Session delivery blocked. The last message was not acknowledged; later messages remain queued. Restart skips the uncertain message—check its outcome before repeating it."
                    HStack {
                        RelaySwap(message, style: .text, alignment: .leading) { message in
                            Text(message)
                                .font(AppTypography.font(.status))
                        }
                        Button("Restart session") { confirmsRecovery = true }
                    }
                    .padding(14)
                    .background(Color.orange.opacity(0.12))
                    .graphicalAlert(
                        "Restart the blocked session?",
                        isPresented: $confirmsRecovery,
                        message: "This ends the foreground agent. Worker runs and queued messages are preserved. The uncertain message will not be automatically repeated.",
                        actions: [GraphicalDialogAction("Restart session", role: .destructive, action: recoverDelivery)]
                    )
                    .transition(.relayElement)
                }
                if case .failed(let message) = session.phase {
                    RelaySwap(message, style: .text, alignment: .leading) { message in
                        Text(message)
                            .font(AppTypography.font(.status))
                            .foregroundStyle(Color.red.opacity(0.88))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.08))
                    .transition(.relayElement)
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: visibleBanners)
            if visibleBanners.contains(true) {
                Divider().overlay(SettingsSurfaceColor.divider)
            }

            ZStack {
                // The terminal only fades, and only once the empty state has
                // left; a restart (new presentation revision) swaps in place.
                if session.presentsTerminal {
                    ZStack {
                        EmbeddedTerminalRepresentable(session: session, takesFocus: takesFocus, hidesInput: hidesInput,
                                                      shown: shown)
                            .id(session.presentationRevision)
                    }
                    // Stays mounted, sized, and hidden while the loader stands
                    // in, then arrives once the loader has left.
                    .opacity(session.loadingStatus == nil ? 1 : 0)
                    .animation(
                        session.loadingStatus == nil
                            ? RelayMotion.enter.delay(DotPresence.replacementDelay)
                            : RelayMotion.exit,
                        value: session.loadingStatus == nil
                    )
                    .transition(.asymmetric(
                        insertion: .opacity.animation(RelayMotion.enter.delay(DotPresence.replacementDelay)),
                        removal: .opacity.animation(RelayMotion.exit)
                    ))
                }
                ZStack {
                    if let loadingStatus = session.loadingStatus {
                        SkeletonLoader(layout: .terminal, label: loadingStatus)
                            .transition(.dotDisintegrateReplacing)
                    } else if !session.presentsTerminal, showsEmptyState {
                        EmbeddedTerminalEmptyState(session: session, sessionControl: sessionControl)
                            .transition(.relayAfterDots(.surface))
                    }
                }
                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: session.loadingStatus == nil)
                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: session.presentsTerminal)
            }
        }
        // The Workspace panel fixes the overall height; the terminal takes
        // what the session tab strip leaves.
        .frame(maxWidth: WorkspaceSurfaceSizing.terminalMaxWidth, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.columnCornerRadius, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    private var visibleBanners: [Bool] {
        let failed: Bool
        if case .failed = session.phase { failed = true } else { failed = false }
        return [
            session.inboxRecoveryBlocker != nil && session.isEmbeddedProcessRunning,
            session.deliveryBlocked,
            failed,
        ]
    }
}

/// What the Agents page shows with no session: why, and the control that
/// starts one, under the copy as in the Done column.
struct EmbeddedTerminalEmptyState: View {
    let session: EmbeddedTerminalSession
    var sessionControl: ProgramSessionControl? = nil

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 10) {
                LucideImage(.squareTerminal, size: 32)
                    .foregroundStyle(ProgramBoardStyle.mutedText)
                Text("Run the Relay session here")
                    .font(AppTypography.font(.sectionHeading))
                    .foregroundStyle(ProgramBoardStyle.secondaryText)
                RelaySwap(emptyStateDetail, style: .text, alignment: .top) { emptyStateDetail in
                    Text(emptyStateDetail)
                        .font(AppTypography.font(.supporting))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 390)
                }
            }
            .accessibilityElement(children: .combine)
            if let sessionControl {
                ProgramSessionPrimaryButton(
                    presentation: sessionControl.presentation,
                    isEnabled: sessionControl.isEnabled,
                    action: sessionControl.action
                )
                .padding(.top, GraphicalTheme.spaceXS)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyStateDetail: String {
        switch session.phase {
        case .external:
            return "This session is running in Terminal.app; end it to run one here."
        case .ended, .exited:
            return "The last session ended."
        case .failed(let message):
            return message
        default:
            return "Your voice session runs here, even with Workspace closed."
        }
    }
}

struct WorkspaceTerminalPanel: View {
    @Bindable var appState: AppState
    @Environment(\.workspaceColumnHeight) private var columnHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // RR-469: the tab strip shows only while a session runs. RR-523: "+"
        // and the empty state's Start both open the agent menu.
        // A session counts from the click that starts it, so the panel turns
        // to it in one step instead of waiting on the launch.
        let running = appState.sessionRegistry.hasLiveSessions || appState.isLaunchingSession
        let starting = appState.panelSessionStarting
        let terminalInsteadOfChat = appState.terminalInsteadOfChat
        let session = appState.embeddedTerminal
        WorkspaceTerminalSurface(
            tabs: running ? appState.pmTabs : [],
            selectedID: appState.activeContext.id,
            addUnavailableReason: appState.pmTabUnavailableReason,
            addableAgents: appState.agentsToAdd,
            addMenuRequested: $appState.agentAddMenuRequested,
            select: { appState.selectPMTab($0) },
            close: { appState.stopPMTab($0) },
            add: { appState.openPMTab(agent: $0) },
            tabStates: appState.agentChat.screen(appState.terminalPanelAgent).tabs
        ) {
            // RR-556: the terminal stays mounted under the chat, so it never
            // restarts or loses its scrollback. The browser is on the right;
            // the terminal shows in the chat's place when Settings asks, or on
            // the right while the agent waits on it (user, 2026-12-15).
            AgentPanelSplit(live: running, terminalInsteadOfChat: terminalInsteadOfChat,
                            agent: appState.terminalPanelAgent,
                            terminalNeeded: appState.agentChat.terminalNeeds[appState.terminalPanelAgent] != nil) {
                AgentChatPanel(
                    model: appState.agentChat,
                    agent: appState.terminalPanelAgent,
                    canMessage: session.phase == .running,
                    isStarting: starting,
                    unavailableReason: Self.unavailableReason(session.phase, starting: starting,
                                                              agent: appState.terminalPanelAgent),
                    workingDirectory: session.workingDirectory,
                    focusRequest: appState.agentChatFocusRequest,
                    chooseFiles: { appState.chooseChatAttachments(completion: $0) },
                    startAgent: { appState.startChatAgent() },
                    cancelRecording: { appState.cancelChatRecording(for: appState.terminalPanelAgent) },
                    switchToTerminal: { appState.showTerminalForAnswer() },
                    openInBrowser: { appState.openInAgentBrowser($0) },
                    provider: appState.config.general.provider
                )
            } terminal: { hidesInput in
                EmbeddedTerminalTab(
                    session: session,
                    recoverDelivery: { appState.recoverBlockedVoiceDelivery() },
                    sessionControl: sessionControl,
                    takesFocus: !running || terminalInsteadOfChat,
                    hidesInput: hidesInput,
                    showsEmptyState: running
                )
            } browser: {
                // RR-651: each agent's pane shows its own orb.
                let agent = appState.terminalPanelAgent
                AgentBrowserPane(agent: agent, isStarting: starting, startStatus: appState.panelStartStatus) { appState.agentOrbActivity(agent, now: $0) }
            }
        }
        // Over the whole surface, so it leaves and arrives in one piece, in
        // place, while the tab strip and the chat change under it.
        .overlay {
            ZStack {
                if !running, !session.presentsTerminal, session.loadingStatus == nil {
                    EmbeddedTerminalEmptyState(session: session, sessionControl: sessionControl)
                        .transition(.relayReplacing(.surface))
                }
            }
            .environment(\.colorScheme, .dark)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: running)
        }
        .frame(maxWidth: WorkspaceSurfaceSizing.terminalMaxWidth)
        .frame(height: columnHeight, alignment: .top)
    }

    private var sessionControl: ProgramSessionControl {
        ProgramSessionControl(
            presentation: ProgramSessionToolbarPresentation.resolve(
                hasActiveSession: appState.hasActiveSession,
                provider: appState.config.general.provider
            ),
            isEnabled: true,
            action: .resolve(hasActiveSession: appState.hasActiveSession,
                             end: { appState.endSession() },
                             start: { _ = appState.newSession(agent: $0) })
        )
    }

    /// Why the chat's text box is off; nil while the agent takes messages.
    static func unavailableReason(_ phase: EmbeddedTerminalSession.Phase, starting: Bool = false,
                                  agent: SessionAgent) -> String? {
        if starting { return "Starting \(agent.name)…" }
        switch phase {
        case .running: return nil
        // RR-634 (Figma 02): the box reads "Starting George…" until it is ready.
        case .preparing, .starting: return "Starting \(agent.name)…"
        default: return "\(agent.name) is not running"
        }
    }
}
