import CoreBluetooth
import Foundation

/// RR-616: the app's Core Bluetooth central for the Relay Ring. It connects to
/// the ring itself, not as a Bluetooth keyboard, so the buttons work with the
/// phone locked (product decision, 2026-11-26).
///
/// No central exists until a ring is paired or the user taps "Pair a ring":
/// creating one is what asks for the Bluetooth permission, so without a ring
/// the app never asks. Once paired, the ring's identifier is saved
/// (`RingPreference`) and the central is created at launch with a restore
/// identifier, so iOS keeps the pending `connect(_:)` while the app is
/// suspended or was ended in the background and relaunches it when the ring
/// comes back. A pending connect never times out, so a ring powered off or
/// out of range reconnects whenever it returns.
///
/// Every characteristic needs an encrypted, bonded link: subscribing to Action
/// the first time triggers iOS's pairing prompt, and the ring is saved only
/// once that subscription succeeds.
@MainActor
@Observable
final class RingController: NSObject {
    enum Phase: Equatable {
        /// No ring paired.
        case unpaired
        /// Scanning for a ring that advertises the Relay Ring service.
        case searching
        /// Found one: connecting, pairing and subscribing.
        case connecting
        case connected
        /// A paired ring that is off or out of range; it reconnects by itself.
        case waiting
        case bluetoothOff
        /// The Bluetooth permission was refused in iOS Settings.
        case bluetoothDenied
        case failed(Failure)
    }

    enum Failure: Equatable {
        /// No ring answered the scan.
        case notFound
        /// The pairing prompt was cancelled or the ring refused the link.
        case notPaired
        /// The ring was put in pairing mode and forgot this iPhone, while iOS
        /// still holds the old bond: iOS cannot connect until the user forgets
        /// the ring in iOS Settings › Bluetooth.
        case staleBond
        /// This iPhone has no Bluetooth LE.
        case unsupported
    }

    /// How long a scan looks for a ring before giving up.
    static let scanTimeout: Duration = .seconds(30)
    static let restoreIdentifier = "com.relayrunner.remote.ring"

    private(set) var phase: Phase
    /// The Battery Service's level, in percent.
    private(set) var batteryPercent: Int?
    /// The ring's own Status: millivolts and charging.
    private(set) var status: RingStatus?
    /// Every Action press, in the order the ring sent them.
    @ObservationIgnored var onAction: ((RingAction) -> Void)?
    /// Fires when `isConnected` changes.
    @ObservationIgnored var onConnectionChange: ((Bool) -> Void)?
    /// Fires when the user forgets the ring.
    @ObservationIgnored var onForget: (() -> Void)?

    var isConnected: Bool { phase == .connected }
    /// A ring is saved, so the app reconnects to it.
    var isPaired: Bool { preference.identifier != nil }

    @ObservationIgnored private let preference: RingPreference
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    /// The user asked to pair and the scan has not found a ring yet.
    @ObservationIgnored private var wantsPairing = false
    @ObservationIgnored private var scanTimeout: Task<Void, Never>?

    init(preference: RingPreference = RingPreference()) {
        self.preference = preference
        phase = preference.identifier == nil ? .unpaired : .waiting
        super.init()
        // A paired ring reconnects from launch, including a launch iOS made
        // in the background to hand back a restored connection.
        if preference.identifier != nil { makeCentral() }
    }

    // MARK: - Settings

    /// "Pair a ring": asks for Bluetooth if it has not been decided, then
    /// scans for a ring and connects to the first one found. Pairing replaces
    /// any ring saved before.
    func pair() {
        disconnect()
        preference.identifier = nil
        batteryPercent = nil
        status = nil
        wantsPairing = true
        phase = .searching
        guard let central else {
            makeCentral()
            return
        }
        centralStateChanged(central)
    }

    /// Stops a pairing still looking for a ring.
    func cancelPairing() {
        guard !isPaired else { return }
        disconnect()
        phase = .unpaired
    }

    /// "Forget ring": disconnects and clears the saved ring. iOS keeps its
    /// bond, so pairing the same ring again needs no prompt.
    func forget() {
        disconnect()
        preference.identifier = nil
        batteryPercent = nil
        status = nil
        setPhase(.unpaired)
        onForget?()
    }

    // MARK: - Internals

    private func makeCentral() {
        central = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier,
        ])
    }

    private func disconnect() {
        wantsPairing = false
        scanTimeout?.cancel()
        scanTimeout = nil
        guard let central else { return }
        if central.isScanning { central.stopScan() }
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        peripheral = nil
    }

    private func setPhase(_ next: Phase) {
        let was = isConnected
        if next != phase { LifecycleLog.note("ring phase \(next) app \(LifecycleLog.appState)") }
        phase = next
        if isConnected != was { onConnectionChange?(isConnected) }
    }

    private func centralStateChanged(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if wantsPairing {
                scan(central)
            } else if isPaired, phase != .failed(.staleBond) {
                reconnect(central)
            }
        case .poweredOff, .resetting:
            // Connections are gone; they come back with `.poweredOn`.
            if wantsPairing || isPaired { setPhase(.bluetoothOff) }
        case .unauthorized:
            // A pairing asked for carries on if Bluetooth is allowed later.
            setPhase(.bluetoothDenied)
        case .unsupported:
            wantsPairing = false
            setPhase(.failed(.unsupported))
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func scan(_ central: CBCentralManager) {
        central.scanForPeripherals(withServices: [RelayRing.service])
        scanTimeout?.cancel()
        // A saved ring is looked for until it turns up; a new one for a while.
        guard !isPaired else {
            setPhase(.waiting)
            return
        }
        setPhase(.searching)
        scanTimeout = Task { [weak self] in
            try? await Task.sleep(for: Self.scanTimeout)
            guard !Task.isCancelled, let self, self.wantsPairing else { return }
            self.wantsPairing = false
            self.central?.stopScan()
            self.setPhase(.failed(.notFound))
        }
    }

    /// Connects to the saved ring, or leaves a pending connect that completes
    /// whenever it is next in range and on.
    private func reconnect(_ central: CBCentralManager) {
        guard let identifier = preference.identifier else { return }
        if peripheral?.identifier != identifier {
            peripheral = central.retrievePeripherals(withIdentifiers: [identifier]).first
        }
        guard let peripheral else {
            // iOS no longer knows it (for example after a reset): find it again.
            wantsPairing = true
            scan(central)
            return
        }
        peripheral.delegate = self
        if peripheral.state == .connected {
            subscribe(peripheral)
        } else {
            setPhase(.waiting)
            if peripheral.state != .connecting { central.connect(peripheral) }
        }
    }

    private func subscribe(_ peripheral: CBPeripheral) {
        if !isConnected { setPhase(.connecting) }
        peripheral.discoverServices([RelayRing.service, RelayRing.batteryService])
    }

    private func found(_ peripheral: CBPeripheral, central: CBCentralManager) {
        guard wantsPairing else { return }
        // While reconnecting by scan, only the saved ring will do.
        if let saved = preference.identifier, peripheral.identifier != saved { return }
        wantsPairing = false
        scanTimeout?.cancel()
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        setPhase(.connecting)
        central.connect(peripheral)
    }

    /// The link went away, or never came up.
    private func lost(_ peripheral: CBPeripheral, error: Error?, central: CBCentralManager) {
        guard peripheral === self.peripheral else { return }
        // A failure already shown waits for the user: Pair again or Forget ring.
        if case .failed = phase { return }
        if let code = (error as? CBError)?.code {
            LifecycleLog.note("ring disconnected: \(code.rawValue)")
        }
        if Self.isStaleBond(error) {
            // Retrying cannot work until the old bond is forgotten in iOS Settings.
            setPhase(.failed(.staleBond))
            return
        }
        guard isPaired else {
            // Lost while pairing: the prompt was cancelled or the ring refused.
            self.peripheral = nil
            setPhase(.failed(.notPaired))
            return
        }
        // Powered off or out of range: wait for it with a pending connect.
        setPhase(.waiting)
        central.connect(peripheral)
    }

    /// iOS reports a bond the ring no longer holds as removed pairing
    /// information; an encryption that times out on connect is the same case.
    nonisolated static func isStaleBond(_ error: Error?) -> Bool {
        guard let code = (error as? CBError)?.code else { return false }
        return code == .peerRemovedPairingInformation || code == .encryptionTimedOut
    }

    /// A subscription refused for want of an encrypted, bonded link: the
    /// pairing prompt was cancelled, or failed.
    nonisolated static func isPairingRefused(_ error: Error?) -> Bool {
        guard let code = (error as? CBATTError)?.code else { return false }
        return code == .insufficientAuthentication || code == .insufficientEncryption
            || code == .insufficientEncryptionKeySize || code == .insufficientAuthorization
    }

    private func discovered(_ service: CBService, in peripheral: CBPeripheral) {
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case RelayRing.action, RelayRing.status:
                // The first encrypted request is what brings up iOS's pairing prompt.
                peripheral.setNotifyValue(true, for: characteristic)
                if characteristic.uuid == RelayRing.status { peripheral.readValue(for: characteristic) }
            case RelayRing.batteryLevel:
                peripheral.readValue(for: characteristic)
                if characteristic.properties.contains(.notify) {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            default:
                break
            }
        }
    }

    private func subscribed(to characteristic: CBCharacteristic, in peripheral: CBPeripheral, error: Error?) {
        guard characteristic.uuid == RelayRing.action else { return }
        if let error {
            LifecycleLog.note("ring subscribe failed: \((error as NSError).domain) \((error as NSError).code)")
            if Self.isStaleBond(error) {
                setPhase(.failed(.staleBond))
            } else if !isPaired || Self.isPairingRefused(error) {
                setPhase(.failed(.notPaired))
            }
            central?.cancelPeripheralConnection(peripheral)
            if !isPaired { self.peripheral = nil }
            return
        }
        LifecycleLog.note("ring action notifying \(characteristic.isNotifying)")
        guard characteristic.isNotifying else { return }
        // Bonded and listening: this is the ring from now on.
        if !isPaired {
            preference.identifier = peripheral.identifier
            LifecycleLog.note("ring paired")
        }
        setPhase(.connected)
    }

    private func received(_ characteristic: CBCharacteristic) {
        guard let value = characteristic.value else { return }
        switch characteristic.uuid {
        case RelayRing.action:
            guard let action = RingAction(value: value) else {
                LifecycleLog.note("ring action unknown: \(value.count) bytes")
                return
            }
            // RR-616: proves the press reached the app, whatever handles it next.
            LifecycleLog.note("ring action \(action) received app \(LifecycleLog.appState)")
            onAction?(action)
        case RelayRing.status:
            if let status = RingStatus(value: value) { self.status = status }
        case RelayRing.batteryLevel:
            if let level = value.first { batteryPercent = min(Int(level), 100) }
        default:
            break
        }
    }
}

// Core Bluetooth calls back on the main queue (`queue: nil`).

extension RingController: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated { centralStateChanged(central) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        MainActor.assumeIsolated {
            guard let saved = preference.identifier,
                  let ring = restored.first(where: { $0.identifier == saved }) else { return }
            LifecycleLog.note("ring restored: \(ring.state.rawValue)")
            peripheral = ring
            ring.delegate = self
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated { found(peripheral, central: central) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard peripheral === self.peripheral else { return }
            subscribe(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        MainActor.assumeIsolated { lost(peripheral, error: error, central: central) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        MainActor.assumeIsolated { lost(peripheral, error: error, central: central) }
    }
}

extension RingController: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            for service in peripheral.services ?? [] {
                switch service.uuid {
                case RelayRing.service:
                    peripheral.discoverCharacteristics([RelayRing.action, RelayRing.status], for: service)
                case RelayRing.batteryService:
                    peripheral.discoverCharacteristics([RelayRing.batteryLevel], for: service)
                default:
                    break
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        MainActor.assumeIsolated { discovered(service, in: peripheral) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated { subscribed(to: characteristic, in: peripheral, error: error) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                LifecycleLog.note("ring value failed: \((error as NSError).domain) \((error as NSError).code)")
                return
            }
            received(characteristic)
        }
    }
}

// MARK: - Settings text

extension RingController {
    /// The line under the ring's Settings row.
    var settingsLine: String { Self.settingsLine(phase: phase, batteryPercent: batteryPercent, status: status) }

    nonisolated static func settingsLine(phase: Phase, batteryPercent: Int?, status: RingStatus?) -> String {
        switch phase {
        case .unpaired:
            return "Use its buttons to talk, play and cancel."
        case .searching:
            return "Looking for your ring… Press a ring button to wake it."
        case .connecting:
            return "Connecting… Allow the pairing request if iOS asks."
        case .connected:
            var parts = ["Connected"]
            if let batteryPercent { parts.append("\(batteryPercent)%") }
            if status?.isCharging == true { parts.append("Charging") }
            return parts.joined(separator: " · ")
        case .waiting:
            return "Not connected. It reconnects when it's on and nearby."
        case .bluetoothOff:
            return "Bluetooth is off. Turn it on in Control Center."
        case .bluetoothDenied:
            return "Bluetooth is off for Relay Remote. Turn it on in iOS Settings."
        case .failed(.notFound):
            return "No ring found. Press a ring button to wake it, or hold both buttons for 3 to 8 seconds to put it in pairing mode."
        case .failed(.notPaired):
            return "Pairing didn't finish. Try again and allow the pairing request."
        case .failed(.staleBond):
            return "Your iPhone still has the ring's old pairing. In iOS Settings › Bluetooth, tap ⓘ next to Relay Ring, choose Forget This Device, then pair again."
        case .failed(.unsupported):
            return "This iPhone can't connect to a Relay Ring."
        }
    }
}
