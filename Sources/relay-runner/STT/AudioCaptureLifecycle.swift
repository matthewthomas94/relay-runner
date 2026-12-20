import AVFAudio
import AudioToolbox
import CoreAudio
import Foundation
import RelayRemoteProtocol

struct AudioInputRoute: Equatable, Sendable {
    let deviceID: AudioObjectID
    let sampleRate: Double
    let channelCount: AVAudioChannelCount
}

enum AudioCaptureFailure: LocalizedError, Equatable {
    case noInput
    case incompatibleFormat(sampleRate: Double, channelCount: AVAudioChannelCount)
    case converterUnavailable(sampleRate: Double, channelCount: AVAudioChannelCount)
    case coreAudio(OSStatus)
    case engineStart(String)

    var errorDescription: String? {
        switch self {
        case .noInput:
            return "No microphone input is currently available. Relay Runner will recover when one returns."
        case .incompatibleFormat(let sampleRate, let channelCount):
            return "The microphone format is unavailable (\(sampleRate) Hz, \(channelCount) channels)."
        case .converterUnavailable(let sampleRate, let channelCount):
            return "The microphone format cannot be converted to 16 kHz mono (\(sampleRate) Hz, \(channelCount) channels)."
        case .coreAudio(let status):
            return "Core Audio could not monitor the system-default microphone (status \(status))."
        case .engineStart(let message):
            return "The microphone capture graph could not start: \(message)"
        }
    }
}

protocol AudioCaptureBackend: AnyObject {
    var onConfigurationChange: ((String) -> Void)? { get set }
    func start(sampleHandler: @escaping ([Float]) -> Void) throws -> AudioInputRoute
    func stop()
}

/// RR-647: reads and changes the system-default input, so a silent Bluetooth
/// microphone can be made to drop and re-establish its headset link.
protocol AudioInputSwitching: AnyObject {
    func isBluetooth(_ deviceID: AudioObjectID) -> Bool
    /// A built-in input device, or nil when the Mac has none.
    func builtInInput() -> AudioObjectID?
    func defaultInput() -> AudioObjectID?
    func setDefaultInput(_ deviceID: AudioObjectID) -> OSStatus
}

protocol DefaultAudioInputMonitoring: AnyObject {
    /// Receives the new system-default input, or nil when it cannot be read.
    var onDefaultInputChanged: ((AudioObjectID?) -> Void)? { get set }
    func start() throws
    func stop()
}

struct AudioCaptureInterruption: Equatable, Sendable {
    enum RecordingOutcome: Equatable, Sendable {
        case idle
        case cancelRecording
    }

    let reasons: Set<String>
    let recordingOutcome: RecordingOutcome
}

struct AudioCaptureRecovery: Equatable, Sendable {
    let previousRoute: AudioInputRoute?
    let route: AudioInputRoute?
    let reasons: Set<String>
    let error: AudioCaptureFailure?
}

/// RR-646: the open input delivers only digital silence, even after one
/// rebuild. Shown in the notch until real input arrives or the device changes.
struct SilentInputNotice: Equatable, Sendable {
    let deviceID: AudioObjectID
    let deviceName: String?

    var title: String {
        "No sound from \(deviceName ?? "the microphone")"
    }

    var body: String {
        "Choose it again as the output in Sound settings, or switch microphones."
    }
}

/// Owns every mutation of the live capture graph on one serial queue. Default-input
/// and captured-device notifications only request a debounced rebuild; they never
/// start or stop capture directly.
final class AudioCaptureLifecycle: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.relayrunner.audio-capture-lifecycle")
    private let backend: AudioCaptureBackend
    private let routeMonitor: DefaultAudioInputMonitoring
    private let recoveryDelay: TimeInterval
    private let sampleHandler: ([Float]) -> Void
    private let isRecording: () -> Bool
    private let deviceName: (AudioObjectID) -> String?
    private let log: (String) -> Void
    private let inputSwitcher: AudioInputSwitching?
    private let inputSwitchHold: TimeInterval

    private var running = false
    private var currentRoute: AudioInputRoute?
    private var recoveryWorkItem: DispatchWorkItem?
    private var recoveryBurstStart = DispatchTime.now()
    private var pendingReasons: Set<String> = []
    /// RR-646: bumped at each backend start, so silence events from an
    /// earlier capture are ignored.
    private var captureGeneration: UInt64 = 0
    private var silence = SilentInputState()
    /// RR-647: the Bluetooth input switch in progress, if any.
    private var inputSwitch: InputSwitch?
    private var inputSwitchWorkItem: DispatchWorkItem?
    /// The built-in input the last switch went through. A later notification
    /// naming it while it is no longer the default is that switch's echo.
    private var switchedThroughInput: AudioObjectID?

    var onWillReconfigure: ((AudioCaptureInterruption) -> Void)?
    var onRecovery: ((AudioCaptureRecovery) -> Void)?
    /// RR-646: a notice to show, or nil to clear the one shown. Called on the
    /// lifecycle queue.
    var onSilentInputNotice: ((SilentInputNotice?) -> Void)?

    /// What the lifecycle has done about digital silence on one device. Kept
    /// across stops, so a dictation that closes the microphone does not earn
    /// the same device another rebuild or a repeated notice.
    private struct SilentInputState {
        var deviceID: AudioObjectID?
        var rebuilt = false
        var noticeShown = false
        /// RR-647: the rebuild was a switch to the built-in input and back.
        var switchedInput = false
    }

    /// RR-647: capture is stopped and the default input is the built-in one
    /// until the switch finishes and restores `original`.
    private struct InputSwitch {
        let original: AudioObjectID
        let previousRoute: AudioInputRoute
        let reasons: Set<String>
        let started: DispatchTime
    }

    /// The capture's samples are 16 kHz mono (`SystemDefaultAudioCaptureBackend`).
    static let deliveredSampleRate = 16_000.0
    static let silentInputReason = "silent-input"
    static let silentBluetoothInputReason = "silent-bluetooth-input"

    init(
        backend: AudioCaptureBackend = SystemDefaultAudioCaptureBackend(),
        routeMonitor: DefaultAudioInputMonitoring = CoreAudioDefaultInputMonitor(),
        recoveryDelay: TimeInterval = 0.5,
        deviceName: @escaping (AudioObjectID) -> String? = audioDeviceName,
        log: @escaping (String) -> Void = RelayUnifiedLog.sink(category: "AudioCapture"),
        inputSwitcher: AudioInputSwitching? = nil,
        inputSwitchHold: TimeInterval = 1.0,
        sampleHandler: @escaping ([Float]) -> Void,
        isRecording: @escaping () -> Bool
    ) {
        self.backend = backend
        self.routeMonitor = routeMonitor
        self.recoveryDelay = recoveryDelay
        self.deviceName = deviceName
        self.log = log
        self.inputSwitcher = inputSwitcher
        self.inputSwitchHold = inputSwitchHold
        self.sampleHandler = sampleHandler
        self.isRecording = isRecording

        backend.onConfigurationChange = { [weak self] reason in
            self?.requestRecovery(reason: reason)
        }
        routeMonitor.onDefaultInputChanged = { [weak self] deviceID in
            self?.requestRecovery(reason: "system-default-input", defaultInput: deviceID)
        }
    }

    /// Recovery waits until route changes have been quiet for `delay`, but never
    /// more than three delays after the burst's first change, so a flapping route
    /// cannot hold capture down.
    static func recoveryDeadline(
        now: DispatchTime,
        burstStart: DispatchTime,
        delay: TimeInterval
    ) -> DispatchTime {
        min(now + delay, burstStart + delay * 3)
    }

    func start() throws -> AudioInputRoute? {
        try queue.sync {
            guard !running else {
                return currentRoute
            }

            running = true
            do {
                try routeMonitor.start()
            } catch {
                running = false
                throw error
            }

            do {
                let route = try startBackend(verifyingSilence: false)
                currentRoute = route
                return route
            } catch let error as AudioCaptureFailure {
                backend.stop()
                currentRoute = nil
                noteSilentInputDevice(nil)
                onRecovery?(AudioCaptureRecovery(
                    previousRoute: nil,
                    route: nil,
                    reasons: ["initial-start"],
                    error: error
                ))
                return nil
            } catch {
                backend.stop()
                routeMonitor.stop()
                running = false
                throw error
            }
        }
    }

    func stop() {
        queue.sync {
            guard running else { return }
            running = false
            finishInputSwitch(restartCapture: false)
            recoveryWorkItem?.cancel()
            recoveryWorkItem = nil
            pendingReasons.removeAll()
            routeMonitor.stop()
            backend.stop()
            currentRoute = nil
        }
    }

    private func requestRecovery(reason: String, defaultInput: AudioObjectID? = nil) {
        queue.async { [weak self] in
            guard let self, self.running else { return }
            // RR-647: the switch's own default-input changes, and anything else
            // while it holds capture closed, are left to the rebuild it ends with.
            if self.inputSwitch != nil { return }
            // A default-input notification that still names the captured device
            // does not affect capture.
            if let defaultInput, defaultInput == self.currentRoute?.deviceID { return }
            // A late notification of the switch to the built-in input, which
            // is no longer the default.
            if let defaultInput, defaultInput == self.switchedThroughInput,
               self.inputSwitcher?.defaultInput() != defaultInput { return }
            self.pendingReasons.insert(reason)

            let now = DispatchTime.now()
            if let pending = self.recoveryWorkItem {
                pending.cancel()
            } else {
                self.recoveryBurstStart = now
                let outcome: AudioCaptureInterruption.RecordingOutcome =
                    self.isRecording() ? .cancelRecording : .idle
                self.onWillReconfigure?(AudioCaptureInterruption(
                    reasons: self.pendingReasons,
                    recordingOutcome: outcome
                ))
            }

            let workItem = DispatchWorkItem { [weak self] in
                self?.performPendingRecovery()
            }
            self.recoveryWorkItem = workItem
            self.queue.asyncAfter(
                deadline: Self.recoveryDeadline(
                    now: now,
                    burstStart: self.recoveryBurstStart,
                    delay: self.recoveryDelay
                ),
                execute: workItem
            )
        }
    }

    private func performPendingRecovery() {
        guard running else {
            recoveryWorkItem = nil
            pendingReasons.removeAll()
            return
        }

        recoveryWorkItem = nil
        let reasons = pendingReasons
        pendingReasons.removeAll()
        let previousRoute = currentRoute
        backend.stop()

        if reasons == [Self.silentBluetoothInputReason], let previousRoute,
           beginInputSwitch(previousRoute: previousRoute, reasons: reasons) {
            return
        }
        // A rebuild for silence alone checks the rebuilt input whether
        // or not a recording is still running: the rebuild ended it.
        rebuildCapture(
            previousRoute: previousRoute,
            reasons: reasons,
            verifyingSilence: reasons == [Self.silentInputReason] || reasons == [Self.silentBluetoothInputReason]
        )
    }

    /// Starts the backend afresh after a stop and reports the outcome.
    private func rebuildCapture(previousRoute: AudioInputRoute?, reasons: Set<String>, verifyingSilence: Bool) {
        do {
            let route = try startBackend(verifyingSilence: verifyingSilence)
            currentRoute = route
            onRecovery?(AudioCaptureRecovery(
                previousRoute: previousRoute,
                route: route,
                reasons: reasons,
                error: nil
            ))
        } catch let error as AudioCaptureFailure {
            currentRoute = nil
            noteSilentInputDevice(nil)
            onRecovery?(AudioCaptureRecovery(
                previousRoute: previousRoute,
                route: nil,
                reasons: reasons,
                error: error
            ))
        } catch {
            currentRoute = nil
            noteSilentInputDevice(nil)
            onRecovery?(AudioCaptureRecovery(
                previousRoute: previousRoute,
                route: nil,
                reasons: reasons,
                error: .engineStart(error.localizedDescription)
            ))
        }
    }

    // MARK: - Digital silence (RR-646)

    /// Starts the backend with the sample handler wrapped in a silence check.
    /// The check runs on the backend's delivery thread, never the HAL IO
    /// thread, and posts to the lifecycle queue only for the capture's first
    /// sound, a reported silence, and the sound that ends it. Silence is
    /// reported during a recording or dictation, or straight after a rebuild
    /// for silence (`verifyingSilence`). Lifecycle queue only.
    private func startBackend(verifyingSilence: Bool) throws -> AudioInputRoute {
        captureGeneration &+= 1
        let generation = captureGeneration
        let handler = sampleHandler
        let isRecording = self.isRecording
        var detector = SilentInputDetector(sampleRate: Self.deliveredSampleRate)
        var heardSound = false
        var reported = false
        // Checking a rebuild ends with the first sound it brings.
        var verifying = verifyingSilence
        let route = try backend.start { [weak self] samples in
            let silentBefore = detector.silentSamples
            _ = detector.observe(samples)
            if detector.silentSamples < samples.count, !heardSound || reported {
                // Real input: the first of this capture, or the end of a reported silence.
                let wasReported = reported
                heardSound = true
                reported = false
                verifying = false
                self?.queue.async {
                    self?.silentInputRecovered(
                        generation: generation,
                        seconds: Double(silentBefore) / Self.deliveredSampleRate,
                        wasReported: wasReported
                    )
                }
            }
            if detector.isSilent, !reported, verifying || isRecording() {
                reported = true
                let seconds = detector.silentSeconds
                self?.queue.async {
                    self?.silentInputDetected(generation: generation, seconds: seconds)
                }
            }
            handler(samples)
        }
        noteSilentInputDevice(route.deviceID)
        return route
    }

    /// A device other than the one silence was tracked for starts afresh,
    /// and any notice about the old one is cleared.
    private func noteSilentInputDevice(_ deviceID: AudioObjectID?) {
        guard silence.deviceID != deviceID else { return }
        let hadNotice = silence.noticeShown
        silence = SilentInputState(deviceID: deviceID)
        if hadNotice {
            log("[AudioCapture] Silent input notice cleared: device changed to \(deviceID.map(String.init) ?? "none")")
            onSilentInputNotice?(nil)
        }
    }

    private func silentInputDetected(generation: UInt64, seconds: Double) {
        guard running, generation == captureGeneration, let route = currentRoute,
              silence.deviceID == route.deviceID, !silence.noticeShown
        else { return }
        let detail = "device=\(route.deviceID) rate=\(route.sampleRate)Hz " +
            "silent=\(String(format: "%.1f", seconds))s"
        if !silence.rebuilt {
            silence.rebuilt = true
            if let builtIn = bluetoothSwitchTarget(for: route.deviceID) {
                log(
                    "[AudioCapture] Silent Bluetooth input detected; switching the default input to " +
                    "\(describe(builtIn)) and back once. \(detail)"
                )
                requestRecovery(reason: Self.silentBluetoothInputReason)
            } else {
                log("[AudioCapture] Silent input detected; rebuilding capture once. \(detail)")
                requestRecovery(reason: Self.silentInputReason)
            }
        } else {
            silence.noticeShown = true
            let after = silence.switchedInput ? "Bluetooth input switch" : "rebuild"
            log("[AudioCapture] Silent input persists after \(after); showing notice. \(detail)")
            onSilentInputNotice?(SilentInputNotice(deviceID: route.deviceID, deviceName: deviceName(route.deviceID)))
        }
    }

    private func silentInputRecovered(generation: UInt64, seconds: Double, wasReported: Bool) {
        guard running, generation == captureGeneration, let route = currentRoute,
              silence.deviceID == route.deviceID
        else { return }
        let hadNotice = silence.noticeShown
        let wasRebuilt = silence.rebuilt
        let wasSwitched = silence.switchedInput
        silence.rebuilt = false
        silence.noticeShown = false
        silence.switchedInput = false
        guard wasReported || hadNotice || wasRebuilt else { return }
        log(
            "[AudioCapture] Input recovered from silence\(wasSwitched ? " after Bluetooth input switch" : ""). " +
            "device=\(route.deviceID) " +
            "rate=\(route.sampleRate)Hz silent=\(String(format: "%.1f", seconds))s"
        )
        if hadNotice { onSilentInputNotice?(nil) }
    }

    // MARK: - Bluetooth input switch (RR-647)

    /// The built-in input to switch a silent Bluetooth `deviceID` through, or
    /// nil when it is not Bluetooth, not the system default, or the Mac has no
    /// other built-in input.
    private func bluetoothSwitchTarget(for deviceID: AudioObjectID) -> AudioObjectID? {
        guard let inputSwitcher, inputSwitcher.isBluetooth(deviceID),
              inputSwitcher.defaultInput() == deviceID,
              let builtIn = inputSwitcher.builtInInput(), builtIn != deviceID
        else { return nil }
        return builtIn
    }

    /// Capture is already stopped. Makes the built-in input the default and
    /// keeps the Bluetooth input closed for `inputSwitchHold`, so the headset
    /// drops its audio link. Returns false, having changed nothing, when the
    /// switch does not apply or the built-in input cannot be selected.
    private func beginInputSwitch(previousRoute: AudioInputRoute, reasons: Set<String>) -> Bool {
        let original = previousRoute.deviceID
        guard let inputSwitcher, let builtIn = bluetoothSwitchTarget(for: original) else { return false }
        let status = inputSwitcher.setDefaultInput(builtIn)
        guard status == noErr else {
            log(
                "[AudioCapture] Bluetooth input switch failed: could not select \(describe(builtIn)) " +
                "(status \(status)); rebuilding capture instead."
            )
            restoreDefaultInput(original)
            return false
        }
        log(
            "[AudioCapture] Bluetooth input switch: default input \(describe(original)) -> " +
            "\(describe(builtIn)); holding for \(String(format: "%.1f", inputSwitchHold))s."
        )
        switchedThroughInput = builtIn
        silence.switchedInput = true
        inputSwitch = InputSwitch(
            original: original,
            previousRoute: previousRoute,
            reasons: reasons,
            started: .now()
        )
        let workItem = DispatchWorkItem { [weak self] in
            self?.finishInputSwitch(restartCapture: true)
        }
        inputSwitchWorkItem = workItem
        queue.asyncAfter(deadline: .now() + inputSwitchHold, execute: workItem)
        return true
    }

    /// Restores the original default input, then rebuilds and checks capture
    /// unless the lifecycle is stopping. Does nothing without a switch.
    private func finishInputSwitch(restartCapture: Bool) {
        guard let pending = inputSwitch else { return }
        inputSwitch = nil
        inputSwitchWorkItem?.cancel()
        inputSwitchWorkItem = nil
        let held = Double(DispatchTime.now().uptimeNanoseconds - pending.started.uptimeNanoseconds) / 1e9
        let restored = restoreDefaultInput(pending.original)
        log(
            "[AudioCapture] Bluetooth input switch: default input back to \(describe(pending.original)) " +
            "after \(String(format: "%.2f", held))s; restore=\(restored ? "ok" : "failed")."
        )
        guard restartCapture, running else { return }
        rebuildCapture(previousRoute: pending.previousRoute, reasons: pending.reasons, verifyingSilence: true)
        if let route = currentRoute {
            log("[AudioCapture] Bluetooth input switch: capture rebuilt on \(describe(route.deviceID)); checking for sound.")
        } else {
            log("[AudioCapture] Bluetooth input switch: capture rebuild failed.")
        }
    }

    /// Makes `deviceID` the default input again if it is not; true once it is.
    @discardableResult
    private func restoreDefaultInput(_ deviceID: AudioObjectID) -> Bool {
        guard let inputSwitcher else { return false }
        if inputSwitcher.defaultInput() == deviceID { return true }
        let status = inputSwitcher.setDefaultInput(deviceID)
        if status != noErr {
            log("[AudioCapture] Could not restore the default input \(describe(deviceID)) (status \(status)).")
        }
        return status == noErr
    }

    private func describe(_ deviceID: AudioObjectID) -> String {
        "device=\(deviceID) \"\(deviceName(deviceID) ?? "unknown")\""
    }

    /// Finishes a pending Bluetooth input switch now instead of after its hold.
    func completeInputSwitchForTesting() {
        queue.sync {
            finishInputSwitch(restartCapture: true)
        }
    }

    /// Waits until every silence event already posted has been handled.
    func drainForTesting() {
        queue.sync {}
    }

    /// Deterministic seam for focused lifecycle tests. Production recovery uses
    /// the bounded delay above so duplicate system notifications collapse.
    func performPendingRecoveryForTesting() {
        queue.sync {
            guard recoveryWorkItem != nil else { return }
            recoveryWorkItem?.cancel()
            performPendingRecovery()
        }
    }
}

/// Captures the system-default input through an input-only AUHAL bound to that
/// device. AVAudioEngine always runs the default output device in a private
/// aggregate, so every engine start and stop powered the speaker amplifier;
/// this unit never enables output.
final class SystemDefaultAudioCaptureBackend: AudioCaptureBackend {
    /// Native-rate frames per delivered chunk, matching the former engine tap.
    static let chunkFrames: AVAudioFrameCount = 8_000
    /// Render scratch per IO cycle. HAL devices do not run larger IO buffers; a
    /// larger cycle is dropped rather than overrun.
    private static let maximumIOFrames: UInt32 = 16_384

    var onConfigurationChange: ((String) -> Void)?

    private let deviceListenerQueue = DispatchQueue(label: "com.relayrunner.captured-input-monitor")
    private var unit: AudioUnit?
    private var renderer: HALInputRenderer?
    private var ring: CaptureChunkRing?
    private var deviceWatch: CapturedDeviceWatch?
    private let levelMeter: InputLevelMeter?

    /// `levelMeter`, when given, receives each IO cycle's loudness.
    init(levelMeter: InputLevelMeter? = nil) {
        self.levelMeter = levelMeter
    }

    func start(sampleHandler: @escaping ([Float]) -> Void) throws -> AudioInputRoute {
        stop()

        let deviceID = try systemDefaultInputDeviceID()
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        var instance: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw AudioCaptureFailure.engineStart("The input audio unit is unavailable.")
        }
        try Self.check(AudioComponentInstanceNew(component, &instance), "create the input unit")
        guard let unit = instance else {
            throw AudioCaptureFailure.engineStart("The input audio unit is unavailable.")
        }
        self.unit = unit

        do {
            return try startCapture(on: unit, deviceID: deviceID, sampleHandler: sampleHandler)
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        deviceWatch?.cancel()
        deviceWatch = nil
        if let unit {
            // Synchronous: the IO thread no longer calls the renderer afterwards.
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            self.unit = nil
        }
        ring?.stop()
        ring = nil
        renderer = nil
        levelMeter?.reset()
    }

    private func startCapture(
        on unit: AudioUnit,
        deviceID: AudioObjectID,
        sampleHandler: @escaping ([Float]) -> Void
    ) throws -> AudioInputRoute {
        // TN2091 order: enable input and disable output before binding the device.
        try Self.setProperty(
            unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1), "enable input"
        )
        try Self.setProperty(
            unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0), "disable output"
        )
        try Self.setProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, deviceID,
            "select the input device"
        )

        var deviceFormat = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try Self.check(
            AudioUnitGetProperty(
                unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &deviceFormat, &size
            ),
            "read the input format"
        )
        guard deviceFormat.mSampleRate > 0, deviceFormat.mChannelsPerFrame > 0,
              let nativeFormat = AVAudioFormat(
                standardFormatWithSampleRate: deviceFormat.mSampleRate,
                channels: deviceFormat.mChannelsPerFrame
              ),
              let ring = CaptureChunkRing(format: nativeFormat, chunkFrames: Self.chunkFrames)
        else {
            throw AudioCaptureFailure.incompatibleFormat(
                sampleRate: deviceFormat.mSampleRate,
                channelCount: deviceFormat.mChannelsPerFrame
            )
        }
        guard let targetFormat = AVAudioFormat(
            standardFormatWithSampleRate: 16_000,
            channels: 1
        ), let converter = AVAudioConverter(from: nativeFormat, to: targetFormat) else {
            throw AudioCaptureFailure.converterUnavailable(
                sampleRate: nativeFormat.sampleRate,
                channelCount: nativeFormat.channelCount
            )
        }

        // The unit converts sample format but not rate, so capture at the device
        // rate and resample to 16 kHz on the delivery thread.
        try Self.setProperty(
            unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
            nativeFormat.streamDescription.pointee, "set the capture format"
        )
        try Self.setProperty(
            unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
            Self.maximumIOFrames, "size the input buffers"
        )
        let renderer = HALInputRenderer(
            unit: unit, ring: ring, maximumFrames: Self.maximumIOFrames, levelMeter: levelMeter
        )
        self.renderer = renderer
        self.ring = ring
        try Self.setProperty(
            unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
            AURenderCallbackStruct(
                inputProc: renderCapturedInput,
                inputProcRefCon: Unmanaged.passUnretained(renderer).toOpaque()
            ),
            "install the input callback"
        )
        try Self.check(AudioUnitInitialize(unit), "initialize the input unit")

        var reportedConversionFailure = false
        ring.start { [weak self] buffer in
            let ratio = 16_000.0 / nativeFormat.sampleRate
            let frameCount = AVAudioFrameCount(Double(buffer.frameLength) * ratio)
            guard frameCount > 0,
                  let converted = AVAudioPCMBuffer(
                    pcmFormat: targetFormat,
                    frameCapacity: frameCount
                  )
            else { return }

            var conversionError: NSError?
            var consumed = false
            converter.convert(to: converted, error: &conversionError) { _, status in
                if consumed {
                    status.pointee = .noDataNow
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return buffer
            }

            if let conversionError {
                if !reportedConversionFailure {
                    reportedConversionFailure = true
                    NSLog("[STTEngine] Audio conversion failed; scheduling recovery: \(conversionError)")
                    self?.onConfigurationChange?("conversion-failure")
                }
                return
            }

            guard let channelData = converted.floatChannelData else { return }
            sampleHandler(Array(UnsafeBufferPointer(
                start: channelData[0],
                count: Int(converted.frameLength)
            )))
        }
        deviceWatch = CapturedDeviceWatch(deviceID: deviceID, queue: deviceListenerQueue) { [weak self] in
            self?.onConfigurationChange?("engine-configuration")
        }
        try Self.check(AudioOutputUnitStart(unit), "start the input unit")

        return AudioInputRoute(
            deviceID: deviceID,
            sampleRate: nativeFormat.sampleRate,
            channelCount: nativeFormat.channelCount
        )
    }

    private static func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else {
            throw AudioCaptureFailure.engineStart("Could not \(action) (status \(status)).")
        }
    }

    private static func setProperty<Value>(
        _ unit: AudioUnit,
        _ property: AudioUnitPropertyID,
        _ scope: AudioUnitScope,
        _ element: AudioUnitElement,
        _ value: Value,
        _ action: String
    ) throws {
        let status = withUnsafePointer(to: value) {
            AudioUnitSetProperty(unit, property, scope, element, $0, UInt32(MemoryLayout<Value>.size))
        }
        try check(status, action)
    }
}

/// HAL IO thread entry point for `HALInputRenderer`.
private func renderCapturedInput(
    _ refCon: UnsafeMutableRawPointer,
    _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    _ timeStamp: UnsafePointer<AudioTimeStamp>,
    _ bus: UInt32,
    _ frameCount: UInt32,
    _ ioData: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    Unmanaged<HALInputRenderer>.fromOpaque(refCon).takeUnretainedValue()
        .render(flags: flags, timeStamp: timeStamp, bus: bus, frameCount: frameCount)
}

/// Real-time half of the capture backend: pulls each IO cycle into
/// preallocated memory and hands it to the ring. Nothing here allocates, locks
/// or runs the sample handler.
private final class HALInputRenderer {
    private let unit: AudioUnit
    private let ring: CaptureChunkRing
    private let maximumFrames: UInt32
    private let buffers: UnsafeMutableAudioBufferListPointer
    private let levelMeter: InputLevelMeter?

    init(unit: AudioUnit, ring: CaptureChunkRing, maximumFrames: UInt32, levelMeter: InputLevelMeter? = nil) {
        self.unit = unit
        self.levelMeter = levelMeter
        self.ring = ring
        self.maximumFrames = maximumFrames
        buffers = AudioBufferList.allocate(maximumBuffers: Int(ring.format.channelCount))
        let byteCount = Int(maximumFrames) * MemoryLayout<Float>.size
        for index in 0..<buffers.count {
            buffers[index].mNumberChannels = 1
            buffers[index].mDataByteSize = UInt32(byteCount)
            buffers[index].mData = UnsafeMutableRawPointer.allocate(
                byteCount: byteCount,
                alignment: MemoryLayout<Float>.alignment
            )
        }
    }

    deinit {
        for buffer in buffers {
            buffer.mData?.deallocate()
        }
        free(buffers.unsafeMutablePointer)
    }

    func render(
        flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        timeStamp: UnsafePointer<AudioTimeStamp>,
        bus: UInt32,
        frameCount: UInt32
    ) -> OSStatus {
        guard frameCount <= maximumFrames else { return kAudioUnitErr_TooManyFramesToProcess }
        let byteSize = frameCount * UInt32(MemoryLayout<Float>.size)
        for index in 0..<buffers.count {
            buffers[index].mDataByteSize = byteSize
        }
        let status = AudioUnitRender(unit, flags, timeStamp, bus, frameCount, buffers.unsafeMutablePointer)
        guard status == noErr else { return status }
        ring.write(buffers, frameCount: Int(frameCount))
        if let levelMeter, let samples = buffers[0].mData?.assumingMemoryBound(to: Float.self) {
            levelMeter.record(samples, count: Int(frameCount))
        }
        return noErr
    }
}

/// Bounded single-producer/single-consumer handoff of fixed-size native-rate
/// chunks from the HAL IO thread to a delivery thread. The IO side only copies
/// into preallocated slots and signals semaphores; conversion and the sample
/// handler run on the delivery thread, as TN2091 recommends for resampling.
final class CaptureChunkRing: @unchecked Sendable {
    let format: AVAudioFormat
    private let chunkFrames: Int
    private let channelCount: Int
    private let slotCount: Int
    private let slots: [AVAudioPCMBuffer]
    /// Channel pointers for every slot, indexed `slot * channelCount + channel`,
    /// so the IO thread never touches the Objective-C buffers.
    private let channelData: UnsafeMutablePointer<UnsafeMutablePointer<Float>>
    private let filled = DispatchSemaphore(value: 0)
    private let vacant = DispatchSemaphore(value: 0)
    private let finished = DispatchSemaphore(value: 0)
    private let stopLock = NSLock()
    private var stopping = false
    private var thread: Thread?

    // IO thread only.
    private var writeSlot = 0
    private var writeFrame = 0
    private var holdsSlot = false
    // Delivery thread only.
    private var readSlot = 0

    init?(format: AVAudioFormat, chunkFrames: AVAudioFrameCount, slotCount: Int = 4) {
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              chunkFrames > 0, slotCount > 0
        else { return nil }
        var slots: [AVAudioPCMBuffer] = []
        for _ in 0..<slotCount {
            guard let slot = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames),
                  slot.floatChannelData != nil
            else { return nil }
            slot.frameLength = chunkFrames
            slots.append(slot)
        }
        let channelCount = Int(format.channelCount)
        let channelData = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(
            capacity: slotCount * channelCount
        )
        for (slotIndex, slot) in slots.enumerated() {
            for channel in 0..<channelCount {
                (channelData + slotIndex * channelCount + channel)
                    .initialize(to: slot.floatChannelData![channel])
            }
        }
        self.format = format
        self.chunkFrames = Int(chunkFrames)
        self.channelCount = channelCount
        self.slotCount = slotCount
        self.slots = slots
        self.channelData = channelData

        // Create both semaphores' kernel objects here rather than on the IO
        // thread at the first contended signal or overflow.
        _ = filled.wait(timeout: .now())
        _ = vacant.wait(timeout: .now())
        for _ in 0..<slotCount {
            vacant.signal()
        }
    }

    deinit {
        channelData.deallocate()
    }

    /// Starts the delivery thread. `deliver` receives each full chunk in order
    /// and must be done with it when it returns.
    func start(deliver: @escaping (AVAudioPCMBuffer) -> Void) {
        guard thread == nil else { return }
        let thread = Thread { [self] in
            while true {
                filled.wait()
                if stopLock.withLock({ stopping }) { break }
                deliver(slots[readSlot])
                readSlot = (readSlot + 1) % slotCount
                vacant.signal()
            }
            finished.signal()
        }
        thread.name = "com.relayrunner.audio-capture-delivery"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    /// IO thread. Copies deinterleaved frames into the current slot and
    /// publishes each slot as it fills. Frames are dropped while the delivery
    /// thread is a whole ring behind.
    func write(_ input: UnsafeMutableAudioBufferListPointer, frameCount: Int) {
        let inputChannels = min(channelCount, input.count)
        var offset = 0
        while offset < frameCount {
            if !holdsSlot {
                guard vacant.wait(timeout: .now()) == .success else { return }
                holdsSlot = true
            }
            let count = min(frameCount - offset, chunkFrames - writeFrame)
            for channel in 0..<inputChannels {
                guard let source = input[channel].mData?.assumingMemoryBound(to: Float.self) else { continue }
                (channelData[writeSlot * channelCount + channel] + writeFrame)
                    .update(from: source + offset, count: count)
            }
            writeFrame += count
            offset += count
            if writeFrame == chunkFrames {
                writeFrame = 0
                writeSlot = (writeSlot + 1) % slotCount
                holdsSlot = false
                filled.signal()
            }
        }
    }

    /// Stops delivery and waits for the delivery thread to exit, dropping any
    /// partial or undelivered chunk. Call only once the IO thread can no longer
    /// write.
    func stop() {
        guard thread != nil else { return }
        stopLock.withLock { stopping = true }
        filled.signal()
        finished.wait()
        thread = nil
    }
}

/// Watches only the captured device, so output-device changes never restart
/// capture, and ignores notifications that leave it alive with the same rate
/// and channel count. Nothing is reported after `cancel()` returns.
private final class CapturedDeviceWatch {
    private static let properties: [(AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
        (kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
        (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
        (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput),
    ]

    private let deviceID: AudioObjectID
    private let queue: DispatchQueue
    private var listener: AudioObjectPropertyListenerBlock?
    private var addresses: [AudioObjectPropertyAddress] = []
    private var isActive = true // `queue` only

    init(deviceID: AudioObjectID, queue: DispatchQueue, onChange: @escaping () -> Void) {
        self.deviceID = deviceID
        self.queue = queue
        let format = CapturedInputFormat(deviceID)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.isActive, CapturedInputFormat(deviceID) != format else { return }
            onChange()
        }
        for (selector, scope) in Self.properties {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectAddPropertyListenerBlock(deviceID, &address, queue, listener) == noErr {
                addresses.append(address)
            }
        }
        self.listener = listener
    }

    func cancel() {
        queue.sync { isActive = false }
        guard let listener else { return }
        for var address in addresses {
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, queue, listener)
        }
        addresses.removeAll()
    }
}

/// The captured device's live input shape; nil once the device is gone.
private struct CapturedInputFormat: Equatable {
    let sampleRate: Float64
    let channelCount: UInt32

    init?(_ deviceID: AudioObjectID) {
        var alive: UInt32 = 0
        var sampleRate: Float64 = 0
        guard readAudioProperty(deviceID, kAudioDevicePropertyDeviceIsAlive, into: &alive), alive != 0,
              readAudioProperty(deviceID, kAudioDevicePropertyNominalSampleRate, into: &sampleRate)
        else { return nil }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return nil
        }
        let list = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { list.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, list) == noErr else {
            return nil
        }
        self.sampleRate = sampleRate
        channelCount = UnsafeMutableAudioBufferListPointer(list.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(0) { $0 + $1.mNumberChannels }
    }
}

private func readAudioProperty<Value>(
    _ objectID: AudioObjectID,
    _ selector: AudioObjectPropertySelector,
    into value: inout Value
) -> Bool {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var size = UInt32(MemoryLayout<Value>.size)
    return withUnsafeMutablePointer(to: &value) {
        AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, $0)
    } == noErr
}

/// RR-646: the device's name as Sound settings shows it, for the silent-input notice.
func audioDeviceName(_ deviceID: AudioObjectID) -> String? {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = withUnsafeMutablePointer(to: &name) {
        AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, $0)
    }
    guard status == noErr, let value = name?.takeRetainedValue() as String?, !value.isEmpty else { return nil }
    return value
}

private func systemDefaultInputDeviceID() throws -> AudioObjectID {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var deviceID = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        0,
        nil,
        &size,
        &deviceID
    )
    guard status == noErr else { throw AudioCaptureFailure.coreAudio(status) }
    guard deviceID != AudioObjectID(kAudioObjectUnknown) else {
        throw AudioCaptureFailure.noInput
    }
    return deviceID
}

/// RR-647: the system-default input through Core Audio.
final class CoreAudioInputSwitcher: AudioInputSwitching {
    func isBluetooth(_ deviceID: AudioObjectID) -> Bool {
        var transport: UInt32 = 0
        guard readAudioProperty(deviceID, kAudioDevicePropertyTransportType, into: &transport) else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    func builtInInput() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return nil }
        return devices.first { deviceID in
            var transport: UInt32 = 0
            return readAudioProperty(deviceID, kAudioDevicePropertyTransportType, into: &transport)
                && transport == kAudioDeviceTransportTypeBuiltIn
                && Self.hasInputStreams(deviceID)
        }
    }

    func defaultInput() -> AudioObjectID? {
        try? systemDefaultInputDeviceID()
    }

    func setDefaultInput(_ deviceID: AudioObjectID) -> OSStatus {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = deviceID
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioObjectID>.size),
            &value
        )
    }

    private static func hasInputStreams(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr && size > 0
    }
}

final class CoreAudioDefaultInputMonitor: DefaultAudioInputMonitoring {
    var onDefaultInputChanged: ((AudioObjectID?) -> Void)?

    private let listenerQueue = DispatchQueue(label: "com.relayrunner.default-input-monitor")
    private var listener: AudioObjectPropertyListenerBlock?

    func start() throws {
        guard listener == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onDefaultInputChanged?(try? systemDefaultInputDeviceID())
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            listenerQueue,
            listener
        )
        guard status == noErr else { throw AudioCaptureFailure.coreAudio(status) }
        self.listener = listener
    }

    func stop() {
        guard let listener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            listenerQueue,
            listener
        )
        self.listener = nil
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
