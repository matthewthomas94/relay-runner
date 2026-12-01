import AppKit
import Carbon
import Foundation
import Observation

/// Where Tailscale stands on this Mac, for the Settings > Relay Remote
/// Tailscale row (RR-555). Relay Remote reaches the Mac away from home only
/// through its Tailscale address.
enum TailscaleState: Hashable {
    enum LoginItem: Hashable {
        case on
        case off
        /// The user refused Relay Runner Automation of System Events.
        case denied
    }

    case checking
    case notInstalled
    case notRunning
    case notConnected
    /// `loginItem` is nil when no Tailscale app was found to add (a CLI-only
    /// install that still holds an address).
    case connected(address: String, loginItem: LoginItem?)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    /// An address wins: the network extension can stay connected while the
    /// app is quit. Otherwise the app's presence, then whether it runs.
    static func resolve(
        appInstalled: Bool,
        appRunning: Bool,
        interfaces: [RelayRemoteHostInfo.InterfaceAddress],
        loginItem: LoginItem?
    ) -> Self {
        if let address = tailscaleIPv4(interfaces) {
            return .connected(address: address, loginItem: appInstalled ? loginItem ?? .off : nil)
        }
        if !appInstalled { return .notInstalled }
        return appRunning ? .notConnected : .notRunning
    }

    static func tailscaleIPv4(_ interfaces: [RelayRemoteHostInfo.InterfaceAddress]) -> String? {
        interfaces.first(where: \.isIPv4Tailscale)?.address
    }
}

/// Copy and buttons for the Tailscale row, resolved from `TailscaleState`.
struct TailscalePresentation: Equatable {
    enum Button: Hashable {
        case install
        case downloadPage
        case open
        case startAtLogin
        case openLoginItems
        case checkAgain
    }

    let title: String
    let description: String
    let buttons: [Button]

    /// Said before the install starts on a standard account, whose own
    /// password can't approve macOS Installer.
    static let administratorNeededForInstall = "Installing Tailscale needs an administrator: macOS Installer asks for an administrator's name and password, then macOS asks to allow Tailscale's network extension. Ask an administrator of this Mac to be there before you start."

    static func resolve(_ state: TailscaleState, isAdministrator: Bool = MacAccount.isAdministrator) -> Self {
        switch state {
        case .checking:
            return Self(title: "Checking Tailscale…", description: "Looking for Tailscale on this Mac.", buttons: [])
        case .notInstalled:
            return Self(
                title: "Tailscale isn't installed",
                description: isAdministrator
                    ? "Relay Remote needs Tailscale to reach this Mac away from home. macOS Installer asks for your password, then macOS asks you to allow Tailscale's network extension."
                    : "Relay Remote needs Tailscale to reach this Mac away from home. \(administratorNeededForInstall)",
                buttons: [.install, .downloadPage, .checkAgain]
            )
        case .notRunning:
            return Self(
                title: "Tailscale isn't running",
                description: "Open Tailscale so Relay Remote can reach this Mac away from home.",
                buttons: [.open, .checkAgain]
            )
        case .notConnected:
            return Self(
                title: "Tailscale isn't connected",
                description: "Sign in to Tailscale from its menu bar icon. Relay Remote reaches this Mac away from home through Tailscale.",
                buttons: [.open, .checkAgain]
            )
        case .connected(let address, let loginItem):
            let reached = "This Mac's Tailscale address is \(address)."
            switch loginItem {
            case .on:
                return Self(title: "Tailscale is connected", description: "\(reached) Tailscale starts at login.", buttons: [.checkAgain])
            case .off:
                return Self(
                    title: "Tailscale is connected",
                    description: "\(reached) Start Tailscale at login so Relay Remote can reach this Mac after a restart.",
                    buttons: [.startAtLogin, .checkAgain]
                )
            case .denied:
                return Self(
                    title: "Tailscale is connected",
                    description: "\(reached) Relay Runner isn't allowed to add Tailscale to your login items. Add it in System Settings › General › Login Items.",
                    buttons: [.openLoginItems, .checkAgain]
                )
            case nil:
                return Self(title: "Tailscale is connected", description: reached, buttons: [.checkAgain])
            }
        }
    }

    /// Devices to pair again: only once Tailscale is connected, and only those
    /// whose pairing code held no Tailscale address, or held no MagicDNS name
    /// while this Mac has one (RR-584).
    static func repairHints(
        state: TailscaleState,
        devices: [RelayRemoteController.Device],
        magicDNSName: String? = nil
    ) -> [String] {
        guard state.isConnected else { return [] }
        return devices.filter { !$0.pairedWithTailscale || (magicDNSName != nil && !$0.pairedWithMagicDNS) }.map {
            "Pair \($0.name) again so it can reach this Mac away from home."
        }
    }
}

/// Checks `pkgutil --check-signature` output for Tailscale's installer:
/// Apple-trusted distribution signature, Developer ID Installer leaf with
/// Tailscale's team id, chained to Apple Root CA.
enum TailscalePackageSignature {
    static let teamID = "W5364U7YZB"

    static func isTrusted(pkgutilOutput output: String, exitStatus: Int32) -> Bool {
        guard exitStatus == 0 else { return false }
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.contains("Status: signed by a developer certificate issued by Apple for distribution") else { return false }
        let chain = lines.filter { $0.range(of: #"^\d+\. "#, options: .regularExpression) != nil }
        guard let leaf = chain.first, let root = chain.last, chain.count >= 2 else { return false }
        return leaf.hasPrefix("1. Developer ID Installer: ")
            && leaf.hasSuffix("(\(teamID))")
            && root.hasSuffix(". Apple Root CA")
    }
}

/// Persistent record of what Tailscale host each paired device's pairing code
/// carried. Devices paired before RR-555 are absent, so they get the re-pair
/// hint once Tailscale is connected. The file is a JSON object of device id to
/// kind; the earlier format, an array of device ids, loads as `.address`.
enum RelayRemoteTailscaleDevices {
    enum Kind: String {
        /// A Tailscale IPv4 address, no MagicDNS name.
        case address
        /// The MagicDNS name and the Tailscale IPv4 address.
        case name
    }

    static func url(environment: RelayRemoteEnvironment) -> URL {
        environment.supportDirectory.appendingPathComponent("relay-remote-tailscale-devices.json")
    }

    static func load(environment: RelayRemoteEnvironment) -> [String: Kind] {
        guard let data = FileManager.default.contents(atPath: url(environment: environment).path) else { return [:] }
        if let entries = try? JSONDecoder().decode([String: String].self, from: data) {
            return entries.compactMapValues(Kind.init(rawValue:))
        }
        if let ids = try? JSONDecoder().decode([String].self, from: data) {
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, Kind.address) })
        }
        return [:]
    }

    /// A nil `kind` removes the device's entry.
    static func set(_ deviceID: String, kind: Kind?, environment: RelayRemoteEnvironment) {
        var entries = load(environment: environment)
        entries[deviceID] = kind
        do {
            try FileManager.default.createDirectory(at: environment.supportDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(entries.mapValues(\.rawValue)).write(to: url(environment: environment), options: .atomic)
        } catch {
            environment.log("tailscale device record update failed: \(error.localizedDescription)")
        }
    }

    /// What a pairing code's host list carries: a MagicDNS name, a Tailscale
    /// IPv4 address, or neither.
    static func kind(of hosts: [String]) -> Kind? {
        if hosts.contains(where: { RelayRemoteHostInfo.normalizedMagicDNSName($0) != nil }) { return .name }
        return includesTailscale(hosts) ? .address : nil
    }

    /// Whether a pairing code's host list holds a Tailscale IPv4 address.
    static func includesTailscale(_ hosts: [String]) -> Bool {
        hosts.contains { host in
            let parts = host.split(separator: ".").compactMap { UInt8($0) }
            return parts.count == 4 && parts[0] == 100 && parts[1] & 0xC0 == 64
        }
    }
}

/// Settings-facing Tailscale setup: detection, the guided install and the
/// login item.
@MainActor
@Observable
final class TailscaleSetup {
    enum InstallStatus: Hashable {
        case idle
        case downloading(Double?)
        case verifying
        case opened
        case failed(String)
    }

    static let bundleIDs = ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"]
    static let packageURL = URL(string: "https://pkgs.tailscale.com/stable/Tailscale-latest-macos.pkg")!
    static let downloadPageURL = URL(string: "https://tailscale.com/download/mac")!
    static let loginItemsSettingsURL = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!

    private(set) var state = TailscaleState.checking
    private(set) var install = InstallStatus.idle
    private(set) var loginItemError: String?
    /// This Mac's MagicDNS name while Tailscale is connected and has one.
    private(set) var magicDNSName: String?

    func refresh() async {
        let appURL = Self.appURL()
        let running = Self.bundleIDs.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
        let interfaces = await Task.detached { RelayRemoteHostInfo.interfaceAddresses() }.value
        var loginItem: TailscaleState.LoginItem?
        if let appURL, TailscaleState.tailscaleIPv4(interfaces) != nil {
            loginItem = await TailscaleLoginItem.status(appPath: appURL.path)
        }
        state = TailscaleState.resolve(appInstalled: appURL != nil, appRunning: running, interfaces: interfaces, loginItem: loginItem)
        magicDNSName = await Task.detached { RelayRemoteHostInfo.currentMagicDNSName(interfaces: interfaces) }.value
    }

    func openTailscale() {
        guard let appURL = Self.appURL() else { return }
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    func startAtLogin() async {
        guard let appURL = Self.appURL() else { return }
        loginItemError = nil
        switch await TailscaleLoginItem.add(appPath: appURL.path) {
        case .added, .denied:
            break
        case .failed(let message):
            loginItemError = "Couldn't add Tailscale to your login items. \(message)"
        }
        await refresh()
    }

    /// Downloads Tailscale's official package, checks its signature and only
    /// then hands it to macOS Installer. Never runs `installer` itself.
    func installTailscale() async {
        switch install {
        case .downloading, .verifying: return
        default: break
        }
        install = .downloading(nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("relay-tailscale-\(UUID().uuidString)", isDirectory: true)
        let package = folder.appendingPathComponent("Tailscale.pkg")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let observer = DownloadProgress { [weak self] fraction in
                Task { @MainActor in
                    guard let self, case .downloading = self.install else { return }
                    self.install = .downloading(fraction)
                }
            }
            let (downloaded, response) = try await URLSession.shared.download(from: Self.packageURL, delegate: observer)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                try? FileManager.default.removeItem(at: downloaded)
                throw TailscaleInstallError.download
            }
            try FileManager.default.moveItem(at: downloaded, to: package)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            install = .failed("Couldn't download Tailscale. Check your connection, or download it from Tailscale's site.")
            return
        }

        install = .verifying
        let trusted = await Task.detached { Self.verify(package: package) }.value
        guard trusted else {
            try? FileManager.default.removeItem(at: folder)
            install = .failed("The downloaded package isn't signed by Tailscale, so it was deleted and not opened.")
            return
        }
        NSWorkspace.shared.open(package)
        install = .opened
    }

    nonisolated static func verify(package: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
        process.arguments = ["--check-signature", package.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return TailscalePackageSignature.isTrusted(
            pkgutilOutput: String(decoding: data, as: UTF8.self),
            exitStatus: process.terminationStatus
        )
    }

    static func appURL() -> URL? {
        bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }
}

private enum TailscaleInstallError: Error {
    case download
}

/// Reports a download's progress from its task.
private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double?) -> Void
    private var observation: NSKeyValueObservation?

    init(onProgress: @escaping @Sendable (Double?) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [onProgress] progress, _ in
            onProgress(progress.totalUnitCount > 0 ? progress.fractionCompleted : nil)
        }
    }
}

/// Adds Tailscale to the user's login items through System Events. There is
/// no supported API for adding another app's login item: `SMAppService`
/// covers only the caller's own bundle and `LSSharedFileList` is gone, so
/// this needs Automation, declared by `NSAppleEventsUsageDescription`.
enum TailscaleLoginItem {
    enum AddResult: Equatable {
        case added
        case denied
        case failed(String)
    }

    static let systemEventsBundleID = "com.apple.systemevents"

    /// Reads the state without prompting: before the user has allowed
    /// Automation it reports `.off`, so Start at Login asks then.
    static func status(appPath: String) async -> TailscaleState.LoginItem {
        await ensureSystemEventsRunning()
        switch permission(askUser: false) {
        case noErr:
            break
        case OSStatus(errAEEventNotPermitted):
            return .denied
        default:
            return .off
        }
        let script = "tell application \"System Events\" to get the path of every login item"
        guard case .success(let paths) = await run(script) else { return .off }
        let wanted = URL(fileURLWithPath: appPath).standardizedFileURL.path
        return paths.contains { URL(fileURLWithPath: $0).standardizedFileURL.path == wanted } ? .on : .off
    }

    static func add(appPath: String) async -> AddResult {
        await ensureSystemEventsRunning()
        let script = "tell application \"System Events\" to make login item at end with properties {path:\"\(escaped(appPath))\", hidden:true}"
        switch await run(script) {
        case .success:
            return .added
        case .failure(let code, let message):
            return code == Int(errAEEventNotPermitted) ? .denied : .failed(message)
        }
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private enum ScriptResult {
        case success([String])
        case failure(Int, String)
    }

    private static func run(_ source: String) async -> ScriptResult {
        await Task.detached {
            var error: NSDictionary?
            guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error) else {
                let code = (error?[NSAppleScript.errorNumber] as? Int) ?? -1
                let message = (error?[NSAppleScript.errorMessage] as? String) ?? "AppleScript error \(code)."
                return ScriptResult.failure(code, message)
            }
            var values: [String] = []
            if result.numberOfItems > 0 {
                for index in 1...result.numberOfItems {
                    if let value = result.atIndex(index)?.stringValue { values.append(value) }
                }
            } else if let value = result.stringValue {
                values.append(value)
            }
            return ScriptResult.success(values)
        }.value
    }

    private static func permission(askUser: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: systemEventsBundleID)
        guard let desc = target.aeDesc else { return OSStatus(procNotFound) }
        return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, askUser)
    }

    private static func ensureSystemEventsRunning() async {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: systemEventsBundleID).isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: systemEventsBundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }
}
