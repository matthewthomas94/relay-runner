import AVFoundation
import AppKit
import ApplicationServices
import Foundation
import IOKit.hid

/// Status for a single macOS privacy permission.
enum PermissionStatus: Equatable {
    /// Granted by the user.
    case granted
    /// User has explicitly denied, OR the API can't distinguish
    /// "denied" from "never prompted" (true for Accessibility).
    case denied
    /// Never prompted.
    case notDetermined
    /// Blocked by a parental control / MDM policy. User cannot grant it
    /// themselves — IT admin action is required. Only Microphone has an
    /// authoritative system signal for this; Accessibility and Input
    /// Monitoring don't expose a "restricted" status.
    case restricted
}

/// Privacy permissions Relay Runner can use. All are optional — the app
/// degrades gracefully when any of them is denied:
/// - Microphone: required to capture speech.
/// - Input Monitoring: the key monitors behind Caps Lock and the global
///   hotkeys (double-tap Shift, Option and Control). Guided setup asks for
///   it on every install, before Accessibility, so key monitoring never
///   hinges on Accessibility, which a managed Mac may not let the person
///   grant or even list (RR-517).
/// - Accessibility: required by Relay Runner's app-hosted Relay Actions
///   tool host to click, type, press keys, scroll, and automate UI. Voice,
///   Caps Lock and the hotkeys don't require it, though an existing
///   Accessibility-only grant still runs the key monitors.
/// - Screen Recording: required by Relay Runner's app-hosted Relay Vision
///   screenshot tool. Without it, the screenshot tool returns a clear error
///   string but the rest of the app keeps working.
/// - Camera: required only by True Whisper, the experimental lip-reading
///   input mode. Not part of guided setup.
enum PermissionKind: String, CaseIterable, Identifiable {
    case microphone
    case accessibility
    case inputMonitoring
    case screenRecording
    case camera

    var id: String { rawValue }

    /// Short human name for the Privacy & Security pane.
    var displayName: String {
        switch self {
        case .microphone:      return "Microphone"
        case .accessibility:   return "Accessibility"
        case .inputMonitoring: return "Input Monitoring"
        case .screenRecording: return "Screen Recording"
        case .camera:          return "Camera"
        }
    }

    static let guidedSetupOrder: [PermissionKind] = [
        .microphone,
        .inputMonitoring,
        .accessibility,
        .screenRecording,
    ]
}

/// Observable source of truth for the app's privacy permission state.
///
/// Permission checks are pure local syscalls so polling is cheap. We poll
/// rather than rely on distributed notifications because macOS doesn't
/// reliably notify apps when permissions flip — polling is the only way
/// to recover automatically when a user grants in Settings. We also
/// hook `didBecomeActive` so a flip-back-to-the-app after granting
/// updates the UI without waiting for a poll tick.
@Observable
final class PermissionsManager {

    private(set) var microphone: PermissionStatus = .notDetermined
    private(set) var accessibility: PermissionStatus = .notDetermined
    private(set) var inputMonitoring: PermissionStatus = .notDetermined
    /// Screen Recording is gated only by Relay Runner's hosted Relay Vision
    /// screenshot path. Voice features work even when this is denied.
    private(set) var screenRecording: PermissionStatus = .notDetermined
    /// Camera is used only by True Whisper lip reading.
    private(set) var camera: PermissionStatus = .notDetermined

    /// Permissions blocked by a device policy. Only populated for
    /// Microphone and Camera — the system reports `.restricted` directly via
    /// `AVCaptureDevice.authorizationStatus`. Accessibility and Input
    /// Monitoring have no equivalent API, so we don't infer policy
    /// blocks for them from "user clicked Open Settings but stayed
    /// denied" any more — that heuristic fired during the 5-30s window
    /// users spend legitimately navigating Settings, producing a
    /// scary "contact your IT admin" warning during normal grants.
    private(set) var likelyRestricted: Set<PermissionKind> = []

    /// Permissions that were granted on a previous run but appear denied
    /// now. Surfaced as a one-time banner so the user understands the
    /// red dots aren't a detection bug — most likely a macOS update or
    /// app reinstall reset TCC for this signing identity. Cleared when
    /// the user acknowledges or the permission is regranted.
    private(set) var resetSinceLastRun: Set<PermissionKind> = []

    /// Called from the main thread whenever any permission transitions between
    /// statuses (e.g. denied → granted). Used by side-effect observers like
    /// the notifier or STT auto-recovery — UI should observe the published
    /// properties above instead.
    @ObservationIgnored
    var onChange: ((PermissionKind, PermissionStatus, PermissionStatus) -> Void)?

    private var pollTimer: Timer?

    @ObservationIgnored
    private var becomeActiveObserver: NSObjectProtocol?

    /// UserDefaults key prefix for last-known status persistence (Phase C).
    private static let lastKnownDefaultsPrefix = "com.relayrunner.lastKnownPermission."

    init() {
        // Capture last-known status from the previous run BEFORE refresh()
        // overwrites it via persistLastKnown.
        let lastKnown = Self.loadLastKnown()
        refresh()
        // Stale-grant detection: any permission previously granted that
        // is now denied gets flagged for the one-time banner. Other
        // transitions (e.g. .notDetermined → .denied) don't look like
        // a regression — the user simply hasn't granted yet.
        for kind in PermissionKind.allCases {
            let prev = lastKnown[kind] ?? .notDetermined
            if prev == .granted && status(for: kind) == .denied {
                resetSinceLastRun.insert(kind)
            }
        }
        // App-active hook: System Settings > Privacy is the most likely
        // thing the user just left when returning to us. Refresh
        // immediately instead of waiting up to a poll interval.
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        stopMonitoring()
        if let obs = becomeActiveObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    /// Read current state of a single permission.
    func status(for kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .microphone:      return microphone
        case .accessibility:   return accessibility
        case .inputMonitoring: return inputMonitoring
        case .screenRecording: return screenRecording
        case .camera:          return camera
        }
    }

    /// True when every first-run voice permission is granted. Relay Runner can
    /// still run with Accessibility / Screen Recording
    /// denied; those are surfaced contextually when a feature needs them.
    var allGranted: Bool {
        microphone == .granted
    }

    var guidedSetupGranted: Bool {
        PermissionKind.guidedSetupOrder.allSatisfy { status(for: $0) == .granted }
    }

    /// The missing permissions that block the default voice path.
    var missing: [PermissionKind] {
        [.microphone].filter { status(for: $0) != .granted }
    }

    /// Clear the stale-grant flag for a single permission (e.g. when the
    /// user dismisses the banner). Re-grants clear the flag automatically.
    func acknowledgeReset(_ kind: PermissionKind) {
        resetSinceLastRun.remove(kind)
    }

    // MARK: - Refresh

    /// Re-read all permission statuses. Publishes updates only on change so
    /// observers don't churn on every tick.
    func refresh() {
        let mic = Self.checkMicrophone()
        let ax = Self.checkAccessibility()
        let im = Self.checkInputMonitoring()
        let sr = Self.checkScreenRecording()
        let cam = Self.checkCamera()
        if mic != microphone {
            let old = microphone; microphone = mic
            onChange?(.microphone, old, mic)
            Self.persistLastKnown(.microphone, status: mic)
            if mic == .granted { resetSinceLastRun.remove(.microphone) }
        }
        if ax != accessibility {
            let old = accessibility; accessibility = ax
            onChange?(.accessibility, old, ax)
            Self.persistLastKnown(.accessibility, status: ax)
            if ax == .granted { resetSinceLastRun.remove(.accessibility) }
        }
        if im != inputMonitoring {
            let old = inputMonitoring; inputMonitoring = im
            onChange?(.inputMonitoring, old, im)
            Self.persistLastKnown(.inputMonitoring, status: im)
            if im == .granted { resetSinceLastRun.remove(.inputMonitoring) }
        }
        if sr != screenRecording {
            let old = screenRecording; screenRecording = sr
            onChange?(.screenRecording, old, sr)
            Self.persistLastKnown(.screenRecording, status: sr)
            if sr == .granted { resetSinceLastRun.remove(.screenRecording) }
        }
        if cam != camera {
            let old = camera; camera = cam
            onChange?(.camera, old, cam)
            Self.persistLastKnown(.camera, status: cam)
            if cam == .granted { resetSinceLastRun.remove(.camera) }
        }
        // Microphone and Camera are the only kinds for which the system reports
        // a real policy lock. Mirror their restricted state into likelyRestricted
        // so views have a single API for "blocked by IT" UI.
        if microphone == .restricted {
            likelyRestricted.insert(.microphone)
        } else {
            likelyRestricted.remove(.microphone)
        }
        if camera == .restricted {
            likelyRestricted.insert(.camera)
        } else {
            likelyRestricted.remove(.camera)
        }
    }

    /// Start periodic re-check. Cheap — all underlying APIs are local
    /// syscalls. Default 1s gives near-instant feedback when a user flips
    /// a toggle in Settings; `didBecomeActive` triggers an extra immediate
    /// refresh on app focus.
    func startMonitoring(interval: TimeInterval = 1.0) {
        stopMonitoring()
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func stopMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: - Request / prompt

    /// Trigger the system microphone prompt. Resolves on main with the result.
    func requestMicrophone(completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            DispatchQueue.main.async {
                self?.setMicrophoneStatus(granted ? .granted : .denied)
                completion(granted)
            }
        }
    }

    private func setMicrophoneStatus(_ newStatus: PermissionStatus) {
        let old = microphone
        microphone = newStatus
        if old != newStatus {
            onChange?(.microphone, old, newStatus)
            Self.persistLastKnown(.microphone, status: newStatus)
        }
        if newStatus == .granted {
            resetSinceLastRun.remove(.microphone)
        }
        if newStatus == .restricted {
            likelyRestricted.insert(.microphone)
        } else {
            likelyRestricted.remove(.microphone)
        }
    }

    /// Ask for microphone access with the in-app macOS prompt, which applies
    /// immediately, instead of sending the user through System Settings.
    func requestMicrophonePrompt(completion: @escaping (Bool) -> Void) {
        refresh()
        switch microphone {
        case .notDetermined:
            requestMicrophone(completion: completion)
        case .denied:
            askAgainAfterDenial(.microphone, completion: completion)
        case .granted:
            completion(true)
        case .restricted:
            completion(false)
        }
    }

    /// macOS caches a microphone or camera denial in the process that saw
    /// it, so asking again here never shows its prompt, not even after the
    /// entry is reset: the request is answered from the cache. Only a
    /// relaunched Relay Runner can ask. AppState decides how to offer that;
    /// without it, System Settings opens on the permission.
    var onAskAgainAfterDenial: ((PermissionKind) -> Void)?

    private func askAgainAfterDenial(_ kind: PermissionKind, completion: @escaping (Bool) -> Void) {
        if let onAskAgainAfterDenial {
            onAskAgainAfterDenial(kind)
        } else {
            openSettings(for: kind)
        }
        completion(false)
    }

    /// Resets only this app's Microphone or Camera entry, so a relaunched
    /// Relay Runner can ask for it again.
    func resetEntryForPromptAfterRelaunch(_ kind: PermissionKind) -> Bool {
        let service: String
        switch kind {
        case .microphone: service = "Microphone"
        case .camera: service = "Camera"
        case .accessibility, .inputMonitoring, .screenRecording: return false
        }
        return Self.resetTCC(service: service, bundleID: Bundle.main.bundleIdentifier ?? "com.relayrunner.app")
    }

    private static let promptAfterRelaunchKey = "com.relayrunner.permissions.promptAfterRelaunch"

    /// Relay Runner relaunched so macOS can ask for `kind` again.
    static func markPromptAfterRelaunch(_ kind: PermissionKind) {
        UserDefaults.standard.set(kind.rawValue, forKey: promptAfterRelaunchKey)
    }

    static func consumePromptAfterRelaunch() -> PermissionKind? {
        let defaults = UserDefaults.standard
        guard let raw = defaults.string(forKey: promptAfterRelaunchKey) else { return nil }
        defaults.removeObject(forKey: promptAfterRelaunchKey)
        return PermissionKind(rawValue: raw)
    }

    private static func resetTCC(service: String, bundleID: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", service, bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            NSLog("[Permissions] tccutil reset \(service) failed: \(error)")
            return false
        }
    }

    /// Trigger the system camera prompt. Resolves on main with the result.
    func requestCamera(completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                self?.setCameraStatus(granted ? .granted : .denied)
                completion(granted)
            }
        }
    }

    private func setCameraStatus(_ newStatus: PermissionStatus) {
        let old = camera
        camera = newStatus
        if old != newStatus {
            onChange?(.camera, old, newStatus)
            Self.persistLastKnown(.camera, status: newStatus)
        }
        if newStatus == .granted {
            resetSinceLastRun.remove(.camera)
        }
        if newStatus == .restricted {
            likelyRestricted.insert(.camera)
        } else {
            likelyRestricted.remove(.camera)
        }
    }

    /// Ask for camera access in-app, like `requestMicrophonePrompt`.
    func requestCameraPrompt(completion: @escaping (Bool) -> Void) {
        refresh()
        switch camera {
        case .notDetermined:
            requestCamera(completion: completion)
        case .denied:
            askAgainAfterDenial(.camera, completion: completion)
        case .granted:
            completion(true)
        case .restricted:
            completion(false)
        }
    }

    /// Trigger the Accessibility system prompt. This doesn't grant directly —
    /// the user still has to toggle the app in System Settings. But calling
    /// this makes Relay Runner *appear* in the Accessibility list, which is
    /// a prerequisite on a fresh install.
    func promptAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeRetainedValue() as String
        let opts: CFDictionary = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    /// Trigger the Input Monitoring system prompt. Same caveat as Accessibility:
    /// on macOS 10.15+ the system only makes the app visible in the list; the
    /// user must toggle it on.
    func promptInputMonitoring() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    /// Force this app to appear in System Settings → Privacy & Security →
    /// Input Monitoring when the user explicitly needs it. macOS only
    /// registers an app's cdhash for kTCCServiceListenEvent when something
    /// actually attempts to install a global event monitor — IOHIDRequestAccess
    /// alone is unreliable for this on ad-hoc-signed builds.
    ///
    /// Install + immediately remove a no-op global key monitor so the cdhash
    /// is registered before the user clicks Open Settings. If the app was
    /// already registered, this is a quick no-op. If permission hasn't been
    /// granted yet, `addGlobalMonitorForEvents` returns nil and no events are
    /// observed — TCC still sees the attempt, which is enough. Must be called
    /// on the main thread (NSEvent monitor lifecycle is main-thread-only).
    func registerForInputMonitoringList() {
        guard let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown], handler: { _ in }) else {
            return
        }
        NSEvent.removeMonitor(monitor)
    }

    /// Open the appropriate Privacy & Security pane in System Settings.
    /// URL scheme is stable across macOS 13 / 14 / 15.
    func openSettings(for kind: PermissionKind) {
        guard let url = URL(string: kind.settingsURL) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Individual status checks

    private static func checkMicrophone() -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:    return .granted
        case .denied:        return .denied
        case .restricted:    return .restricted
        case .notDetermined: return .notDetermined
        @unknown default:    return .notDetermined
        }
    }

    private static func checkCamera() -> PermissionStatus {
        cameraStatus(for: AVCaptureDevice.authorizationStatus(for: .video))
    }

    static func cameraStatus(for authorization: AVAuthorizationStatus) -> PermissionStatus {
        switch authorization {
        case .authorized:    return .granted
        case .denied:        return .denied
        case .restricted:    return .restricted
        case .notDetermined: return .notDetermined
        @unknown default:    return .notDetermined
        }
    }

    private static func checkAccessibility() -> PermissionStatus {
        // AXIsProcessTrusted() cannot distinguish "never prompted" from
        // "denied" — both return false. Callers that care about the
        // difference should track whether they've called promptAccessibility()
        // in this session.
        AXIsProcessTrusted() ? .granted : .denied
    }

    private static func checkInputMonitoring() -> PermissionStatus {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return .granted
        case kIOHIDAccessTypeDenied:  return .denied
        case kIOHIDAccessTypeUnknown: return .notDetermined
        default:                      return .notDetermined
        }
    }

    /// Screen Recording is checked via CGPreflightScreenCaptureAccess (macOS 11+).
    /// This API doesn't trigger a prompt — it just reads current TCC state.
    /// To actually prompt, the app invokes CGRequestScreenCaptureAccess or the
    /// hosted `screenshot` tool. Either path attributes the grant to Relay
    /// Runner because the gated call runs in the app process.
    private static func checkScreenRecording() -> PermissionStatus {
        // The preflight API returns true only when granted; otherwise we
        // can't tell .denied from .notDetermined here. Treat both as .denied
        // — the screenshot tool's failure path tells the user how to grant
        // and surfaces the same Settings deep-link as other permissions.
        return CGPreflightScreenCaptureAccess() ? .granted : .denied
    }

    /// Trigger the system Screen Recording prompt. Like Accessibility, this
    /// just makes the app appear in the Privacy pane — the user still has to
    /// flip the toggle in System Settings. Calling it pre-emptively is OK.
    func promptScreenRecording() {
        // CGRequestScreenCaptureAccess registers the app's cdhash with TCC
        // for kTCCServiceScreenCapture if it isn't already registered. Returns
        // true if the user has already granted; false otherwise. Either way,
        // the app appears in System Settings → Privacy & Security → Screen
        // Recording afterward.
        _ = CGRequestScreenCaptureAccess()
    }

    // MARK: - Last-known status persistence

    private static func loadLastKnown() -> [PermissionKind: PermissionStatus] {
        var result: [PermissionKind: PermissionStatus] = [:]
        let defaults = UserDefaults.standard
        for kind in PermissionKind.allCases {
            let key = lastKnownDefaultsPrefix + kind.rawValue
            if let raw = defaults.string(forKey: key),
               let status = PermissionStatus.fromStored(raw) {
                result[kind] = status
            }
        }
        return result
    }

    private static func persistLastKnown(_ kind: PermissionKind, status: PermissionStatus) {
        let key = lastKnownDefaultsPrefix + kind.rawValue
        UserDefaults.standard.set(status.storedValue, forKey: key)
    }
}

private extension PermissionStatus {
    var storedValue: String {
        switch self {
        case .granted:       return "granted"
        case .denied:        return "denied"
        case .notDetermined: return "notDetermined"
        case .restricted:    return "restricted"
        }
    }

    static func fromStored(_ raw: String) -> PermissionStatus? {
        switch raw {
        case "granted":       return .granted
        case "denied":        return .denied
        case "notDetermined": return .notDetermined
        case "restricted":    return .restricted
        default:              return nil
        }
    }
}

extension PermissionKind {
    /// The permission guided setup asks for so Caps Lock and the global
    /// hotkeys never hinge on Accessibility, which a managed Mac may not let
    /// the person grant (RR-517).
    static let keyMonitoring: PermissionKind = .inputMonitoring

    /// Either grant lets global key monitors receive events. Input Monitoring
    /// is what setup requests now; Accessibility still counts so existing
    /// installs that only granted it keep their hotkeys after upgrading.
    static let keyMonitoringGrants: Set<PermissionKind> = [.inputMonitoring, .accessibility]

    /// Whether Caps Lock and the global hotkeys have their grant, given each
    /// permission's status: granted when Input Monitoring or Accessibility
    /// is, otherwise Input Monitoring's status, the one setup asks for.
    static func keyMonitoringStatus(_ status: (PermissionKind) -> PermissionStatus) -> PermissionStatus {
        if keyMonitoringGrants.contains(where: { status($0) == .granted }) { return .granted }
        return status(keyMonitoring)
    }

    /// The Privacy & Security row's name. macOS 27 renamed the Accessibility
    /// row (kTCCServiceAccessibility) "Device Control and Data Access".
    func settingsPaneName(macOSMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> String {
        if self == .accessibility, macOSMajorVersion >= 27 {
            return "Device Control and Data Access"
        }
        return displayName
    }

    /// Deep-link URL for the Privacy & Security subpane. The legacy
    /// `com.apple.preference.security` id still routes on macOS 13–27: the
    /// macOS 27 Privacy extension declares it as its legacy id, allows the
    /// URL scheme, and still reveals `Privacy_Accessibility` and
    /// `Privacy_ListenEvent`.
    var settingsURL: String {
        switch self {
        case .microphone:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .inputMonitoring:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        case .screenRecording:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .camera:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        }
    }
}
