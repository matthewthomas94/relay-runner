import XCTest
@testable import relay_runner

/// RR-555: the Tailscale row's states, the installer signature check and the
/// re-pair hint.
final class RelayRemoteTailscaleTests: XCTestCase {
    private let lan = RelayRemoteHostInfo.InterfaceAddress(name: "en0", bytes: [192, 168, 1, 5], prefixLength: 24)
    private let tailnet = RelayRemoteHostInfo.InterfaceAddress(name: "utun4", bytes: [100, 101, 2, 3], prefixLength: 32)

    // MARK: State

    func testATailscaleIPv4InterfaceCountsAsConnectedAndALANOnlyOneDoesNot() {
        XCTAssertEqual(TailscaleState.tailscaleIPv4([lan, tailnet]), "100.101.2.3")
        XCTAssertNil(TailscaleState.tailscaleIPv4([lan]))
        // 100.128.x.x is outside 100.64.0.0/10.
        XCTAssertNil(TailscaleState.tailscaleIPv4([.init(name: "en1", bytes: [100, 128, 0, 1], prefixLength: 16)]))

        XCTAssertEqual(
            TailscaleState.resolve(appInstalled: true, appRunning: true, interfaces: [lan, tailnet], loginItem: .on),
            .connected(address: "100.101.2.3", loginItem: .on)
        )
        XCTAssertEqual(TailscaleState.resolve(appInstalled: true, appRunning: true, interfaces: [lan], loginItem: nil), .notConnected)
    }

    func testStatesResolveFromInstallRunningAndInterfaces() {
        XCTAssertEqual(TailscaleState.resolve(appInstalled: false, appRunning: false, interfaces: [lan], loginItem: nil), .notInstalled)
        XCTAssertEqual(TailscaleState.resolve(appInstalled: true, appRunning: false, interfaces: [lan], loginItem: nil), .notRunning)
        XCTAssertEqual(
            TailscaleState.resolve(appInstalled: true, appRunning: true, interfaces: [tailnet], loginItem: nil),
            .connected(address: "100.101.2.3", loginItem: .off)
        )
    }

    // MARK: Presentation

    func testNotInstalledOffersTheInstallerAndTheDownloadPage() {
        let p = TailscalePresentation.resolve(.notInstalled)
        XCTAssertEqual(p.title, "Tailscale isn't installed")
        XCTAssertTrue(p.description.contains("Relay Remote needs Tailscale to reach this Mac away from home"))
        XCTAssertEqual(p.buttons, [.install, .downloadPage, .checkAgain])
    }

    func testStandardAccountIsToldTheInstallNeedsAnAdministratorBeforeStarting() {
        let standard = TailscalePresentation.resolve(.notInstalled, isAdministrator: false)
        XCTAssertTrue(standard.description.contains("needs an administrator"))
        XCTAssertEqual(standard.buttons, [.install, .downloadPage, .checkAgain])
        let admin = TailscalePresentation.resolve(.notInstalled, isAdministrator: true)
        XCTAssertFalse(admin.description.contains("administrator"))
    }

    func testInstalledButNotRunningOffersOpen() {
        let p = TailscalePresentation.resolve(.notRunning)
        XCTAssertEqual(p.title, "Tailscale isn't running")
        XCTAssertEqual(p.buttons, [.open, .checkAgain])
    }

    func testRunningButNotConnectedSaysToSignInFromTheMenuBar() {
        let p = TailscalePresentation.resolve(.notConnected)
        XCTAssertEqual(p.title, "Tailscale isn't connected")
        XCTAssertTrue(p.description.contains("Sign in to Tailscale from its menu bar icon"))
        XCTAssertEqual(p.buttons, [.open, .checkAgain])
    }

    func testConnectedWithTheLoginItemShowsTheAddressAndNoStartButton() {
        let p = TailscalePresentation.resolve(.connected(address: "100.101.2.3", loginItem: .on))
        XCTAssertEqual(p.title, "Tailscale is connected")
        XCTAssertTrue(p.description.contains("100.101.2.3"))
        XCTAssertTrue(p.description.contains("Tailscale starts at login"))
        XCTAssertEqual(p.buttons, [.checkAgain])
    }

    func testConnectedWithoutTheLoginItemOffersStartAtLogin() {
        let p = TailscalePresentation.resolve(.connected(address: "100.101.2.3", loginItem: .off))
        XCTAssertTrue(p.description.contains("100.101.2.3"))
        XCTAssertEqual(p.buttons, [.startAtLogin, .checkAgain])
    }

    func testDeniedAutomationFallsBackToLoginItemsSettings() {
        let p = TailscalePresentation.resolve(.connected(address: "100.101.2.3", loginItem: .denied))
        XCTAssertTrue(p.description.contains("Login Items"))
        XCTAssertEqual(p.buttons, [.openLoginItems, .checkAgain])
    }

    func testEveryStateButCheckingHasCheckAgain() {
        let states: [TailscaleState] = [.notInstalled, .notRunning, .notConnected, .connected(address: "100.64.0.1", loginItem: nil)]
        for state in states {
            XCTAssertEqual(TailscalePresentation.resolve(state).buttons.last, .checkAgain, "\(state)")
        }
    }

    // MARK: Re-pair hint

    func testRepairHintOnlyOnceConnectedAndOnlyForDevicesWithoutATailscaleAddress() {
        let old = RelayRemoteController.Device(id: "a", name: "Old iPhone", fingerprint: "SHA256:a", restrictedToNetwork: false)
        let new = RelayRemoteController.Device(
            id: "b", name: "New iPhone", fingerprint: "SHA256:b", restrictedToNetwork: false, pairedWithTailscale: true
        )
        XCTAssertEqual(
            TailscalePresentation.repairHints(state: .connected(address: "100.64.0.1", loginItem: .on), devices: [old, new]),
            ["Pair Old iPhone again so it can reach this Mac away from home."]
        )
        for state: TailscaleState in [.checking, .notInstalled, .notRunning, .notConnected] {
            XCTAssertEqual(TailscalePresentation.repairHints(state: state, devices: [old, new], magicDNSName: "mac.tail1.ts.net"), [], "\(state)")
        }
    }

    func testRepairHintForACodeWithAnAddressButNoMagicDNSName() {
        let connected = TailscaleState.connected(address: "100.64.0.1", loginItem: .on)
        let missing = RelayRemoteController.Device(id: "a", name: "Missing", fingerprint: "SHA256:a", restrictedToNetwork: false)
        let addressOnly = RelayRemoteController.Device(
            id: "b", name: "Address", fingerprint: "SHA256:b", restrictedToNetwork: false, pairedWithTailscale: true
        )
        let named = RelayRemoteController.Device(
            id: "c", name: "Named", fingerprint: "SHA256:c", restrictedToNetwork: false,
            pairedWithTailscale: true, pairedWithMagicDNS: true
        )
        let again = { (name: String) -> String in "Pair \(name) again so it can reach this Mac away from home." }
        XCTAssertEqual(
            TailscalePresentation.repairHints(state: connected, devices: [missing, addressOnly, named], magicDNSName: "mac.tail1.ts.net"),
            [again("Missing"), again("Address")]
        )
        // MagicDNS off: no name to carry, so an address-only device gets no hint.
        XCTAssertEqual(
            TailscalePresentation.repairHints(state: connected, devices: [missing, addressOnly, named]),
            [again("Missing")]
        )
    }

    func testPairingHostsWithATailscaleAddressAreRecognised() {
        XCTAssertTrue(RelayRemoteTailscaleDevices.includesTailscale(["mac.local", "192.168.1.5", "100.101.2.3"]))
        XCTAssertFalse(RelayRemoteTailscaleDevices.includesTailscale(["mac.local", "192.168.1.5", "100.128.0.1"]))
    }

    func testTheTailscaleDeviceRecordAddsAndRemoves() throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("rrts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        var environment = RelayRemoteEnvironment.live
        environment.supportDirectory = support
        RelayRemoteTailscaleDevices.set("phone-1", kind: .address, environment: environment)
        RelayRemoteTailscaleDevices.set("phone-2", kind: .name, environment: environment)
        XCTAssertEqual(RelayRemoteTailscaleDevices.load(environment: environment), ["phone-1": .address, "phone-2": .name])
        RelayRemoteTailscaleDevices.set("phone-1", kind: nil, environment: environment)
        XCTAssertEqual(RelayRemoteTailscaleDevices.load(environment: environment), ["phone-2": .name])
    }

    func testARecordInTheEarlierArrayFormatLoadsAsAddressOnly() throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("rrts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        var environment = RelayRemoteEnvironment.live
        environment.supportDirectory = support
        try Data(#"["phone-1","phone-2"]"#.utf8).write(to: RelayRemoteTailscaleDevices.url(environment: environment))
        XCTAssertEqual(RelayRemoteTailscaleDevices.load(environment: environment), ["phone-1": .address, "phone-2": .address])
        RelayRemoteTailscaleDevices.set("phone-3", kind: .name, environment: environment)
        XCTAssertEqual(
            RelayRemoteTailscaleDevices.load(environment: environment),
            ["phone-1": .address, "phone-2": .address, "phone-3": .name]
        )
    }

    func testUnpairingClearsTheDevicesRecord() throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("rrts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        var environment = RelayRemoteEnvironment.live
        environment.supportDirectory = support
        environment.home = support
        RelayRemoteTailscaleDevices.set("phone-1", kind: .name, environment: environment)
        try RelayRemoteDevices.unpair(deviceID: "phone-1", environment: environment)
        XCTAssertEqual(RelayRemoteTailscaleDevices.load(environment: environment), [:])
    }

    func testThePairingCodeKindIsNameThenAddressThenNone() {
        typealias Devices = RelayRemoteTailscaleDevices
        XCTAssertEqual(Devices.kind(of: ["mac.local", "192.168.1.5", "mac.tail1.ts.net", "100.101.2.3"]), .name)
        XCTAssertEqual(Devices.kind(of: ["mac.local", "192.168.1.5", "100.101.2.3"]), .address)
        XCTAssertNil(Devices.kind(of: ["mac.local", "192.168.1.5"]))
    }

    // MARK: Pairing host list

    private typealias Interface = RelayRemoteHostInfo.Interface
    private let lanInterface = Interface(address: "192.168.1.5", cidr: "192.168.1.0/24", isTailscale: false)
    private let tailscaleInterface = Interface(address: "100.101.2.3", cidr: "100.64.0.0/10", isTailscale: true)

    private func hosts(
        _ interfaces: [Interface]? = nil,
        timeout: TimeInterval = 1,
        name: @escaping @Sendable (String) -> String?
    ) -> [String] {
        RelayRemoteHostInfo.hostCandidates(
            localHostName: "Mac", interfaces: interfaces ?? [lanInterface, tailscaleInterface], magicDNSName: name, lookupTimeout: timeout
        )
    }

    func testTheMagicDNSNameSitsDirectlyBeforeTheTailscaleAddress() {
        XCTAssertEqual(
            hosts { _ in "Mac.Tail1234.ts.net." },
            ["Mac.local", "192.168.1.5", "mac.tail1234.ts.net", "100.101.2.3"]
        )
    }

    func testWithoutAMagicDNSNameTheHostListIsUnchanged() {
        let today = ["Mac.local", "192.168.1.5", "100.101.2.3"]
        XCTAssertEqual(hosts { _ in nil }, today, "MagicDNS off or lookup failed")
        XCTAssertEqual(hosts { _ in "mac.example.com" }, today, "not a .ts.net name")
        XCTAssertEqual(hosts { _ in "-bad name.ts.net" }, today, "invalid characters")
        XCTAssertEqual(hosts { _ in ".ts.net" }, today, "no host label")
        XCTAssertEqual(hosts([lanInterface]) { _ in "mac.tail1.ts.net" }, ["Mac.local", "192.168.1.5"], "Tailscale not connected")
    }

    func testAStalledNameSourceDelaysThePairingCodeByAtMostAboutASecond() {
        let started = Date()
        let result = hosts(timeout: 0.3) { _ in
            Thread.sleep(forTimeInterval: 3)
            return "mac.tail1.ts.net"
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
        XCTAssertEqual(result, ["Mac.local", "192.168.1.5", "100.101.2.3"])
    }

    // MARK: Installer signature

    /// `pkgutil --check-signature` output for Tailscale 1.104.7, 2026-11-28.
    static let tailscaleOutput = """
    Package "Tailscale-1.104.7-macos.pkg":
       Status: signed by a developer certificate issued by Apple for distribution
       Notarization: trusted by the Apple notary service
       Signed with a trusted timestamp on: 2026-11-12 22:43:46 +0000
       Certificate Chain:
        1. Developer ID Installer: Tailscale Inc. (W5364U7YZB)
           Expires: 2028-12-12 15:02:21 +0000
           SHA256 Fingerprint:
               1E 77 DE 6F E4 7D 42 69 84 C5 AA 18 0D 58 1F 32 46 19 7F 73 C0 C7
               13 27 7B 84 40 08 B9 36 E0 93
           ------------------------------------------------------------------------
        2. Developer ID Certification Authority
           Expires: 2031-09-17 00:00:00 +0000
           ------------------------------------------------------------------------
        3. Apple Root CA
           Expires: 2035-02-09 21:40:36 +0000

    """

    func testTailscalesSignatureIsTrusted() {
        XCTAssertTrue(TailscalePackageSignature.isTrusted(pkgutilOutput: Self.tailscaleOutput, exitStatus: 0))
    }

    func testAnotherDevelopersSignatureIsRejected() {
        let other = Self.tailscaleOutput.replacingOccurrences(
            of: "Developer ID Installer: Tailscale Inc. (W5364U7YZB)",
            with: "Developer ID Installer: Tailscale Inc. (ABCDE12345)"
        )
        XCTAssertFalse(TailscalePackageSignature.isTrusted(pkgutilOutput: other, exitStatus: 0))
        let application = Self.tailscaleOutput.replacingOccurrences(of: "Developer ID Installer:", with: "Developer ID Application:")
        XCTAssertFalse(TailscalePackageSignature.isTrusted(pkgutilOutput: application, exitStatus: 0))
    }

    func testUnsignedUntrustedOrFailedChecksAreRejected() {
        XCTAssertFalse(TailscalePackageSignature.isTrusted(pkgutilOutput: Self.tailscaleOutput, exitStatus: 1))
        let untrusted = Self.tailscaleOutput.replacingOccurrences(
            of: "Status: signed by a developer certificate issued by Apple for distribution",
            with: "Status: signed by untrusted certificate"
        )
        XCTAssertFalse(TailscalePackageSignature.isTrusted(pkgutilOutput: untrusted, exitStatus: 0))
        XCTAssertFalse(TailscalePackageSignature.isTrusted(pkgutilOutput: "Package \"x.pkg\":\n   Status: no signature\n", exitStatus: 1))
        let selfRooted = Self.tailscaleOutput.replacingOccurrences(of: "3. Apple Root CA", with: "3. Someone Root CA")
        XCTAssertFalse(TailscalePackageSignature.isTrusted(pkgutilOutput: selfRooted, exitStatus: 0))
    }

    func testAppleScriptPathsAreEscaped() {
        XCTAssertEqual(TailscaleLoginItem.escaped(#"/Apps/Odd "name"\x.app"#), #"/Apps/Odd \"name\"\\x.app"#)
    }
}
