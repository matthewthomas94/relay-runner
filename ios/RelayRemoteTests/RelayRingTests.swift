import CoreBluetooth
import XCTest
@testable import RelayRemote

/// RR-616: the Relay Ring's protocol and what each press does.
@MainActor
final class RelayRingTests: XCTestCase {
    // MARK: - Action

    func testActionBytesMapToRecordPlayAndCancel() {
        XCTAssertEqual(RingAction(value: Data([1])), .record)
        XCTAssertEqual(RingAction(value: Data([2])), .play)
        XCTAssertEqual(RingAction(value: Data([3])), .cancel)
    }

    func testUnknownOrMalformedActionsAreIgnored() {
        XCTAssertNil(RingAction(value: Data([0])))
        XCTAssertNil(RingAction(value: Data([4])))
        XCTAssertNil(RingAction(value: Data()))
        XCTAssertNil(RingAction(value: Data([1, 2])))
        // Raw button edges never reach the action mapping.
        XCTAssertNil(RingAction(value: Data([0x11])))
    }

    func testActionReadsFromASlicedValue() {
        let value = Data([9, 2]).dropFirst()
        XCTAssertEqual(RingAction(value: value), .play)
    }

    // MARK: - Status

    func testStatusIsLittleEndianMillivoltsThenCharging() {
        // 4092 mV, as the ring reported on the bench: 0x0FFC.
        XCTAssertEqual(RingStatus(value: Data([0xFC, 0x0F, 0x00])), RingStatus(millivolts: 4092, isCharging: false))
        XCTAssertEqual(RingStatus(value: Data([0x74, 0x0E, 0x01])), RingStatus(millivolts: 3700, isCharging: true))
        XCTAssertEqual(RingStatus(value: Data([0xFF, 0xFF, 0x01]))?.millivolts, 65535)
    }

    func testMalformedStatusIsIgnored() {
        XCTAssertNil(RingStatus(value: Data()))
        XCTAssertNil(RingStatus(value: Data([0xFC, 0x0F])))
        XCTAssertNil(RingStatus(value: Data([0xFC, 0x0F, 0x00, 0x00])))
        XCTAssertNil(RingStatus(value: Data([0xFC, 0x0F, 0x02])), "charging is only 0 or 1")
    }

    // MARK: - Mapping

    private func decide(_ action: RingAction, talking: Bool = false, playing: Bool = false,
                        waiting: Bool = false) -> RingCommand {
        RingCommand.decide(action, RingCommand.Context(isTalking: talking, isPlaying: playing, hasWaiting: waiting))
    }

    func testRecordTogglesTalking() {
        XCTAssertEqual(decide(.record), .startTalking)
        XCTAssertEqual(decide(.record, talking: true), .sendTalking)
    }

    func testRecordWhilePlayingStartsTalkingWhichBargesIn() {
        XCTAssertEqual(decide(.record, playing: true), .startTalking)
        XCTAssertEqual(decide(.record, playing: true, waiting: true), .startTalking)
        // The second press still sends, whatever else is going on.
        XCTAssertEqual(decide(.record, talking: true, playing: true, waiting: true), .sendTalking)
    }

    func testPlayPlaysTheWaitingReplyOrReplaysTheLast() {
        XCTAssertEqual(decide(.play, waiting: true), .play)
        XCTAssertEqual(decide(.play), .replay)
    }

    func testPlayDoesNotReplayOverAReplyOrAnUtterance() {
        XCTAssertEqual(decide(.play, playing: true), .nothing)
        XCTAssertEqual(decide(.play, talking: true), .nothing)
        XCTAssertEqual(decide(.play, playing: true, waiting: true), .play, "a waiting reply still plays")
    }

    func testCancelDropsTheUtteranceFirst() {
        XCTAssertEqual(decide(.cancel, talking: true), .cancelTalking)
        XCTAssertEqual(decide(.cancel, talking: true, playing: true), .cancelTalking)
    }

    func testCancelStopsPlaybackOtherwiseDoesNothing() {
        XCTAssertEqual(decide(.cancel, playing: true), .stopPlayback)
        XCTAssertEqual(decide(.cancel), .nothing)
        XCTAssertEqual(decide(.cancel, waiting: true), .nothing, "a waiting reply is left waiting")
    }

    // MARK: - Pairing state

    private func preference() -> RingPreference {
        let suite = "RelayRingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return RingPreference(defaults: defaults)
    }

    func testThePairedRingIsRemembered() {
        let preference = preference()
        XCTAssertNil(preference.identifier)
        let id = UUID()
        preference.identifier = id
        XCTAssertEqual(preference.identifier, id)
        preference.identifier = nil
        XCTAssertNil(preference.identifier)
    }

    func testWithoutARingNothingIsAskedFor() {
        // No saved ring: no central, so no Bluetooth prompt, and Settings offers pairing.
        let ring = RingController(preference: preference())
        XCTAssertEqual(ring.phase, .unpaired)
        XCTAssertFalse(ring.isPaired)
        XCTAssertFalse(ring.isConnected)
    }

    func testStaleBondAndRefusedPairingAreRecognised() {
        XCTAssertTrue(RingController.isStaleBond(CBError(.peerRemovedPairingInformation)))
        XCTAssertTrue(RingController.isStaleBond(CBError(.encryptionTimedOut)))
        XCTAssertFalse(RingController.isStaleBond(CBError(.connectionTimeout)))
        XCTAssertFalse(RingController.isStaleBond(nil))
        XCTAssertTrue(RingController.isPairingRefused(CBATTError(.insufficientAuthentication)))
        XCTAssertTrue(RingController.isPairingRefused(CBATTError(.insufficientEncryption)))
        XCTAssertFalse(RingController.isPairingRefused(CBATTError(.readNotPermitted)))
    }

    func testSettingsLineShowsBatteryAndCharging() {
        let charging = RingStatus(millivolts: 4092, isCharging: true)
        XCTAssertEqual(RingController.settingsLine(phase: .connected, batteryPercent: 82, status: charging),
                       "Connected · 82% · Charging")
        XCTAssertEqual(RingController.settingsLine(phase: .connected, batteryPercent: 82,
                                                   status: RingStatus(millivolts: 4092, isCharging: false)),
                       "Connected · 82%")
        XCTAssertEqual(RingController.settingsLine(phase: .connected, batteryPercent: nil, status: nil), "Connected")
    }

    func testAStaleBondExplainsHowToForgetTheRingInIOSSettings() {
        let line = RingController.settingsLine(phase: .failed(.staleBond), batteryPercent: nil, status: nil)
        XCTAssertTrue(line.contains("Forget This Device"))
        XCTAssertTrue(line.contains("Bluetooth"))
    }

    // MARK: - The app

    func testAPressWithoutAPairedMacDoesNothing() {
        let model = AppModel(ring: RingController(preference: preference()))
        model.ringPressed(.record)
        XCTAssertNil(model.voice)
    }

    /// The log names what iOS refused by its four characters, as Apple's
    /// documentation does, so a background Record can be read from Console.
    func testAudioSessionErrorsAreLoggedWithTheirFourCharacterCode() {
        XCTAssertEqual(AudioSessionController.describe(NSError(domain: NSOSStatusErrorDomain, code: 561_145_187)),
                       "561145187 '!rec'")
        XCTAssertEqual(AudioSessionController.describe(NSError(domain: NSOSStatusErrorDomain, code: 560_557_684)),
                       "560557684 '!int'")
        XCTAssertEqual(AudioSessionController.describe(NSError(domain: NSOSStatusErrorDomain, code: -50)), "-50")
    }

    // MARK: - Recording away from the app

    /// iOS starts the microphone in the background only for a Push to Talk
    /// transmission, so a Record press away from the app goes through the
    /// joined channel; in the app it records as the Talk control does.
    func testRecordAwayFromTheAppGoesThroughPushToTalk() {
        XCTAssertEqual(RingCommand.talkRoute(away: true, channelJoined: true), .pushToTalk)
        XCTAssertEqual(RingCommand.talkRoute(away: false, channelJoined: true), .direct)
        XCTAssertEqual(RingCommand.talkRoute(away: false, channelJoined: false), .direct)
        // No channel (Push to Talk unavailable, or not joined yet): the app's own recording.
        XCTAssertEqual(RingCommand.talkRoute(away: true, channelJoined: false), .direct)
    }

    /// The device crash: a start iOS refused left the input tap on, and the
    /// next press's `installTap` raised an exception. A failed start takes
    /// the tap off, so the next press installs it again.
    func testAFailedMicrophoneStartTakesTheTapOffForTheNextPress() async throws {
        let input = FakeInput()
        struct Refused: Error {}
        do {
            try await SpeechRecognizer.startCapture(installTap: input.install,
                                                    start: { throw Refused() },
                                                    undo: input.undo)
            XCTFail("the refused start is reported")
        } catch is Refused {
        }
        XCTAssertFalse(input.tapped)
        XCTAssertEqual(input.undone, 1)

        try await SpeechRecognizer.startCapture(installTap: input.install, start: {}, undo: input.undo)
        XCTAssertTrue(input.tapped)
        XCTAssertEqual(input.installs, 2)
        XCTAssertFalse(input.installedTwice, "a second tap on the same bus is what AVAudioEngine refuses")
        XCTAssertEqual(input.undone, 1, "a start that works keeps its tap")
    }

    /// Stands in for the engine's input node: a tap on a bus that already
    /// has one is the condition `AVAudioEngine` raises an exception for.
    private final class FakeInput {
        var tapped = false
        var installs = 0
        var installedTwice = false
        var undone = 0

        func install() {
            if tapped { installedTwice = true }
            tapped = true
            installs += 1
        }

        func undo() {
            tapped = false
            undone += 1
        }
    }
}
