import AVFoundation
import Foundation
import PushToTalk

/// RR-616: Apple's Push to Talk channel for the Relay Ring, so a Record press
/// can record with the phone locked or the app in the background.
///
/// iOS refuses to start the microphone from the background, even with the
/// audio session held (`AUIOClient_StartIO` fails with 'what', on device).
/// Push to Talk is the sanctioned exception: an app joined to a channel may
/// begin transmitting from the background when a Bluetooth accessory's
/// characteristic changes, and the system then activates the audio session
/// for recording. The app joins one channel, "Relay Ring", while a ring is
/// paired; joining is allowed only in the foreground, and the system keeps the
/// channel across launches (restoration). Nothing is ever received through
/// it: replies keep coming over the Mac's channel, and the ephemeral push
/// token is not used.
///
/// The ring's presses in the foreground keep the app's own recording; only
/// presses away from the app go through the channel (`RingCommand.talkRoute`).
@MainActor
final class RingTalkChannel: NSObject {
    /// The one channel, fixed so restoration finds it again.
    nonisolated static let channelID = UUID(uuidString: "52520000-7265-6c61-792d-72696e670100")!
    nonisolated static let name = "Relay Ring"

    private(set) var isJoined = false
    private(set) var isTransmitting = false
    /// The app asked to transmit and has not asked to stop.
    private var wantsTransmit = false
    private var manager: PTChannelManager?
    private var settingUp = false
    private var joinWhenReady = false

    /// A transmission began, from the app's request or from the system's own
    /// Talk button.
    var onBegan: (() -> Void)?
    /// The system activated the audio session: recording can start.
    var onActivated: (() -> Void)?
    /// The transmission ended, whoever ended it.
    var onEnded: (() -> Void)?
    var onDeactivated: (() -> Void)?
    /// A transmission the app asked for was refused.
    var onRefused: (() -> Void)?

    /// Creates the channel manager. Apple asks for it at launch, so the
    /// system restores the channel; also called when a ring is first paired.
    func setUp() {
        guard manager == nil, !settingUp else { return }
        settingUp = true
        Task {
            do {
                let manager = try await PTChannelManager.channelManager(delegate: self, restorationDelegate: self)
                self.manager = manager
                isJoined = manager.activeChannelUUID == Self.channelID
                LifecycleLog.note("push to talk ready: joined \(isJoined)")
            } catch {
                // For example on the simulator, or without the entitlement:
                // ring presses away from the app then try the app's own recording.
                LifecycleLog.note("push to talk unavailable: \((error as NSError).domain) \((error as NSError).code)")
            }
            settingUp = false
            if joinWhenReady { join() }
        }
    }

    /// Joins the channel. Only possible in the foreground.
    func join() {
        guard let manager else {
            joinWhenReady = true
            setUp()
            return
        }
        joinWhenReady = false
        guard !isJoined else { return }
        manager.requestJoinChannel(channelUUID: Self.channelID,
                                   descriptor: PTChannelDescriptor(name: Self.name, image: nil))
    }

    /// The ring was forgotten.
    func leave() {
        joinWhenReady = false
        guard let manager, isJoined else { return }
        manager.leaveChannel(channelUUID: Self.channelID)
    }

    /// Asks to transmit. False when there is no joined channel to do it.
    func beginTransmitting() -> Bool {
        guard let manager, isJoined else { return false }
        wantsTransmit = true
        manager.requestBeginTransmitting(channelUUID: Self.channelID)
        return true
    }

    /// Ends the transmission, or one still being asked for once it begins.
    func stopTransmitting() {
        guard wantsTransmit || isTransmitting else { return }
        wantsTransmit = false
        if isTransmitting { manager?.stopTransmitting(channelUUID: Self.channelID) }
    }

    // MARK: - Events

    private func joined() {
        isJoined = true
        // Otherwise a headset's button would start a transmission instead of
        // playing or pausing the user's audio.
        manager?.setAccessoryButtonEventsEnabled(false, channelUUID: Self.channelID, completionHandler: nil)
    }

    private func left() {
        isJoined = false
        isTransmitting = false
        wantsTransmit = false
    }

    private func began(byApp: Bool) {
        isTransmitting = true
        if byApp, !wantsTransmit {
            // Stopped while the request was on its way.
            manager?.stopTransmitting(channelUUID: Self.channelID)
            return
        }
        wantsTransmit = true
        onBegan?()
    }

    private func ended() {
        isTransmitting = false
        wantsTransmit = false
        onEnded?()
    }

    private func refused() {
        wantsTransmit = false
        onRefused?()
    }
}

// The system calls these on its own queue; state lives on the main actor.

extension RingTalkChannel: PTChannelManagerDelegate {
    nonisolated func channelManager(_ channelManager: PTChannelManager, didJoinChannel channelUUID: UUID,
                                    reason: PTChannelJoinReason) {
        LifecycleLog.note("push to talk joined: reason \(reason.rawValue)")
        Task { @MainActor in joined() }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didLeaveChannel channelUUID: UUID,
                                    reason: PTChannelLeaveReason) {
        LifecycleLog.note("push to talk left: reason \(reason.rawValue)")
        Task { @MainActor in left() }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, failedToJoinChannel channelUUID: UUID,
                                    error: Error) {
        LifecycleLog.note("push to talk join failed: \((error as NSError).domain) \((error as NSError).code)")
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, channelUUID: UUID,
                                    didBeginTransmittingFrom source: PTChannelTransmitRequestSource) {
        LifecycleLog.note("push to talk began: source \(source.rawValue)")
        Task { @MainActor in began(byApp: source == .developerRequest) }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, channelUUID: UUID,
                                    didEndTransmittingFrom source: PTChannelTransmitRequestSource) {
        LifecycleLog.note("push to talk ended: source \(source.rawValue)")
        Task { @MainActor in ended() }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager,
                                    failedToBeginTransmittingInChannel channelUUID: UUID, error: Error) {
        LifecycleLog.note("push to talk refused: \((error as NSError).domain) \((error as NSError).code)")
        Task { @MainActor in refused() }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didActivate audioSession: AVAudioSession) {
        LifecycleLog.note("push to talk audio activated")
        Task { @MainActor in onActivated?() }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didDeactivate audioSession: AVAudioSession) {
        LifecycleLog.note("push to talk audio deactivated")
        Task { @MainActor in onDeactivated?() }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, receivedEphemeralPushToken pushToken: Data) {
        // Not used: nothing is sent to the phone through Push to Talk.
    }

    nonisolated func incomingPushResult(channelManager: PTChannelManager, channelUUID: UUID,
                                        pushPayload: [String: Any]) -> PTPushResult {
        // No push is ever sent for this channel (the token is not used).
        .leaveChannel
    }
}

extension RingTalkChannel: PTChannelRestorationDelegate {
    nonisolated func channelDescriptor(restoredChannelUUID channelUUID: UUID) -> PTChannelDescriptor {
        PTChannelDescriptor(name: Self.name, image: nil)
    }
}
