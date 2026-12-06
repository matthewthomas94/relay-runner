import CoreBluetooth
import Foundation

/// RR-616: the Relay Ring's Bluetooth protocol, fixed by its firmware (a
/// separate hardware repository). The ring only sends actions; audio always
/// comes from the phone's current input.
enum RelayRing {
    /// Advertised, so a scan finds only rings.
    static let service = CBUUID(string: "52520000-7265-6c61-792d-72696e670000")
    /// Raw button edges, for testing the firmware only; the app does not subscribe.
    static let button = CBUUID(string: "52520001-7265-6c61-792d-72696e670000")
    /// Read and notify: battery millivolts (uint16 little-endian), then charging 0/1.
    static let status = CBUUID(string: "52520002-7265-6c61-792d-72696e670000")
    /// Notify, one byte: `RingAction`.
    static let action = CBUUID(string: "52520003-7265-6c61-792d-72696e670000")
    /// The standard Battery Service and its Battery Level (a percentage).
    static let batteryService = CBUUID(string: "180F")
    static let batteryLevel = CBUUID(string: "2A19")
}

/// One press the ring's firmware reports on the Action characteristic.
enum RingAction: UInt8, Equatable {
    case record = 1
    case play = 2
    case cancel = 3

    /// The Action characteristic's value: exactly one known byte, otherwise nil.
    init?(value: Data) {
        guard value.count == 1, let action = RingAction(rawValue: value[value.startIndex]) else { return nil }
        self = action
    }
}

/// The Status characteristic.
struct RingStatus: Equatable {
    let millivolts: Int
    let isCharging: Bool

    /// Three bytes: millivolts (uint16 little-endian), then charging `0`/`1`.
    /// Anything else is not a status the firmware sends.
    init?(value: Data) {
        let bytes = [UInt8](value)
        guard bytes.count == 3, bytes[2] <= 1 else { return nil }
        millivolts = Int(bytes[0]) | Int(bytes[1]) << 8
        isCharging = bytes[2] == 1
    }

    init(millivolts: Int, isCharging: Bool) {
        self.millivolts = millivolts
        self.isCharging = isCharging
    }
}

/// What a ring press does to the voice layer, decided from what the phone is
/// doing at the press. Pure, so each case is unit-tested.
enum RingCommand: Equatable {
    /// Open an utterance, which barges in on a reply (`pressToTalkBegan`).
    case startTalking
    /// Finish the utterance and send it (`pressToTalkEnded`).
    case sendTalking
    /// Drop the utterance without sending it (`cancelTalking`).
    case cancelTalking
    /// Play the waiting reply (`play`).
    case play
    /// Nothing is waiting: play the last reply again (`replay`).
    case replay
    /// Silence the reply playing (`stop`).
    case stopPlayback
    case nothing

    /// What the phone is doing when a press arrives.
    struct Context: Equatable {
        /// Capturing an utterance, including one still opening.
        var isTalking = false
        /// A reply is playing, or its audio is on its way.
        var isPlaying = false
        /// A reply is waiting for Play.
        var hasWaiting = false
    }

    /// How a Record press opens the microphone.
    enum TalkRoute: Equatable {
        /// The app's own recording, as the on-screen Talk control does.
        case direct
        /// Through the Push to Talk channel (`RingTalkChannel`): away from the
        /// app iOS starts the microphone only for a transmission.
        case pushToTalk
    }

    /// RR-616: in the app the press records as the Talk control does; away
    /// from it, through the joined Push to Talk channel. Without one it
    /// tries the app's own recording, which iOS refuses there.
    static func talkRoute(away: Bool, channelJoined: Bool) -> TalkRoute {
        away && channelJoined ? .pushToTalk : .direct
    }

    static func decide(_ action: RingAction, _ context: Context) -> RingCommand {
        switch action {
        case .record:
            // Tap to toggle (user, 2026-12-05), not hold to talk.
            return context.isTalking ? .sendTalking : .startTalking
        case .play:
            if context.hasWaiting { return .play }
            // Already playing: a second reply on top would only interrupt it.
            if context.isPlaying || context.isTalking { return .nothing }
            return .replay
        case .cancel:
            if context.isTalking { return .cancelTalking }
            if context.isPlaying { return .stopPlayback }
            return .nothing
        }
    }
}

/// The paired ring's Core Bluetooth identifier, so the app reconnects to it
/// by itself. Stored in `UserDefaults`; nil when no ring is paired, in which
/// case the app never creates a central and never asks for Bluetooth.
struct RingPreference {
    static let key = "relayRing.identifier"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var identifier: UUID? {
        get { defaults.string(forKey: Self.key).flatMap(UUID.init(uuidString:)) }
        nonmutating set { defaults.set(newValue?.uuidString, forKey: Self.key) }
    }
}
