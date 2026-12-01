import CoreImage
import Foundation
import Observation

/// Settings-facing state for Relay Remote: Remote Login detection, the
/// active pairing attempt, and the paired devices read from `authorized_keys`.
@MainActor
@Observable
final class RelayRemoteController {
    static let shared = RelayRemoteController()

    enum RemoteLoginState: Hashable {
        case checking
        case available
        case unavailable
    }

    /// The QR image only; the payload it encodes is never kept.
    struct PairingCode: Hashable {
        let pairingID: UUID
        let image: CGImage
        let expiresAt: Date
        /// The payload's non-secret fields, for Relay App (RR-459). The
        /// one-time pairing key and token exist only in the image.
        let details: PairingDetails

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.pairingID == rhs.pairingID }
        func hash(into hasher: inout Hasher) { hasher.combine(pairingID) }
    }

    struct PairingDetails: Hashable {
        let pairingID: String
        let user: String
        let hosts: [String]
        let port: Int
    }

    enum Phase: Hashable {
        case idle
        case starting
        case showingCode(PairingCode)
        case confirming(RelayRemotePairingRequest)
        case finished(RelayRemotePairingOutcome)
    }

    struct Device: Identifiable, Hashable {
        let id: String
        let name: String
        let fingerprint: String
        let restrictedToNetwork: Bool
        /// Its pairing code held this Mac's Tailscale address (RR-555).
        var pairedWithTailscale = false
        /// Its pairing code also held this Mac's MagicDNS name (RR-584).
        var pairedWithMagicDNS = false
    }

    private(set) var remoteLogin = RemoteLoginState.checking
    private(set) var phase = Phase.idle
    private(set) var devices: [Device] = []
    private(set) var errorMessage: String?
    var restrictToNetwork = false
    let tailscale = TailscaleSetup()

    @ObservationIgnored private let environment: RelayRemoteEnvironment
    @ObservationIgnored private let hostCandidates: @Sendable () -> [String]
    @ObservationIgnored private let networkRanges: @Sendable () -> [String]
    @ObservationIgnored private var session: RelayRemotePairingSession?
    @ObservationIgnored private var attempt: UUID?
    @ObservationIgnored private var pendingDecision: CheckedContinuation<RelayRemotePairingDecision, Never>?

    init(
        environment: RelayRemoteEnvironment = .live,
        hostCandidates: @escaping @Sendable () -> [String] = { RelayRemoteHostInfo.hostCandidates() },
        networkRanges: @escaping @Sendable () -> [String] = { RelayRemoteHostInfo.networkRanges() }
    ) {
        self.environment = environment
        self.hostCandidates = hostCandidates
        self.networkRanges = networkRanges
    }

    func refresh() async {
        let port = environment.sshPort
        let available = await Task.detached { RemoteLoginProbe.hasSSHBanner(port: port) }.value
        remoteLogin = available ? .available : .unavailable
        reloadDevices()
    }

    func reloadDevices() {
        do {
            let names = RelayRemoteDeviceNames.load(environment: environment)
            let withTailscale = RelayRemoteTailscaleDevices.load(environment: environment)
            devices = try environment.authorizedKeys.deviceKeys().map { key in
                Device(
                    id: key.deviceID,
                    name: names[key.deviceID] ?? key.deviceID,
                    fingerprint: key.publicKey.fingerprint,
                    restrictedToNetwork: key.restrictedToNetwork,
                    pairedWithTailscale: withTailscale[key.deviceID] != nil,
                    pairedWithMagicDNS: withTailscale[key.deviceID] == .name
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func beginPairing() {
        guard session == nil else { return }
        let attempt = UUID()
        let session = RelayRemotePairingSession(
            environment: environment,
            hostCandidates: hostCandidates,
            networkRanges: networkRanges,
            confirm: { [weak self] request in
                await self?.requestDecision(request, attempt: attempt) ?? .deny
            },
            onFinish: { [weak self] outcome in
                await self?.pairingFinished(outcome, attempt: attempt)
            }
        )
        self.session = session
        self.attempt = attempt
        errorMessage = nil
        restrictToNetwork = false
        phase = .starting

        Task {
            do {
                let payload = try await session.start()
                let image = RelayRemoteQRCode.image(for: payload.encoded())
                guard self.attempt == attempt else { return }
                guard let image else {
                    await session.cancel()
                    errorMessage = "Couldn't draw the pairing code."
                    return
                }
                phase = .showingCode(PairingCode(
                    pairingID: attempt,
                    image: image,
                    expiresAt: Date().addingTimeInterval(RelayRemotePairingSession.lifetime),
                    details: PairingDetails(
                        pairingID: payload.pairingID, user: payload.user, hosts: payload.hosts, port: payload.port
                    )
                ))
            } catch {
                guard self.attempt == attempt else { return }
                self.session = nil
                self.attempt = nil
                phase = .idle
                errorMessage = error.localizedDescription
            }
        }
    }

    func cancelPairing() {
        let session = self.session
        self.session = nil
        attempt = nil
        phase = .idle
        pendingDecision?.resume(returning: .deny)
        pendingDecision = nil
        Task { await session?.cancel() }
    }

    func decide(allow: Bool) {
        pendingDecision?.resume(returning: allow ? .allow(restrictToNetwork: restrictToNetwork) : .deny)
        pendingDecision = nil
    }

    func dismissOutcome() {
        if case .finished = phase { phase = .idle }
    }

    func unpair(_ device: Device) {
        do {
            try RelayRemoteDevices.unpair(deviceID: device.id, environment: environment)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        reloadDevices()
    }

    private func requestDecision(_ request: RelayRemotePairingRequest, attempt: UUID) async -> RelayRemotePairingDecision {
        guard self.attempt == attempt else { return .deny }
        phase = .confirming(request)
        return await withCheckedContinuation { pendingDecision = $0 }
    }

    private func pairingFinished(_ outcome: RelayRemotePairingOutcome, attempt: UUID) {
        guard self.attempt == attempt else { return }
        session = nil
        self.attempt = nil
        pendingDecision?.resume(returning: .deny)
        pendingDecision = nil
        phase = .finished(outcome)
        reloadDevices()
    }
}

enum RelayRemoteQRCode {
    /// Renders `message` as a crisp QR image. The bytes are not retained.
    static func image(for message: Data, scale: CGFloat = 8) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(message, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) else { return nil }
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(output, from: output.extent)
    }
}
