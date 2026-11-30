import Foundation

/// RR-571: why a setup step stopped. Shell steps report it on their output as
/// `RELAY_ERROR:<item>:<reason>`; in-app steps build a `SetupFailure`
/// directly. The raw values are the support-diagnostics `error_code`s.
enum SetupFailureReason: String, CaseIterable {
    case noNetwork = "no_network"
    case proxyBlocked = "proxy_blocked"
    case serverUnavailable = "server_unavailable"
    case diskFull = "disk_full"
    case checksumMismatch = "checksum_mismatch"
    case installerFailed = "installer_failed"
    case signInCancelled = "sign_in_cancelled"
    case signInFailed = "sign_in_failed"
    case permissionDenied = "permission_denied"
    case serviceNotStarted = "service_not_started"
    case gitUnavailable = "git_unavailable"
    case componentMissing = "component_missing"
    case unknown

    /// What went wrong, in words a non-technical person follows.
    var cause: String {
        switch self {
        case .noNetwork: return "no internet"
        case .proxyBlocked: return "a proxy or firewall on this network blocked it"
        case .serverUnavailable: return "the download server didn't answer"
        case .diskFull: return "this Mac is out of disk space"
        case .checksumMismatch: return "the download arrived damaged"
        case .installerFailed: return "its installer didn't finish"
        case .signInCancelled: return "it was cancelled"
        case .signInFailed: return "it didn't finish"
        case .permissionDenied: return "macOS didn't let Relay Runner save its files"
        case .serviceNotStarted: return "it didn't start"
        case .gitUnavailable: return "Relay Runner couldn't find a working Git"
        case .componentMissing: return "part of Relay Runner is missing"
        case .unknown: return "something unexpected went wrong"
        }
    }

    /// What to do about it.
    var remedy: String {
        switch self {
        case .noNetwork:
            return "Check your connection. Try again picks up where it left off."
        case .proxyBlocked:
            return "Try another network, or ask whoever runs this one to allow it. Try again picks up where it left off."
        case .serverUnavailable:
            return "Wait a minute. Try again picks up where it left off."
        case .diskFull:
            return "Free up some space. Try again picks up where it left off."
        case .checksumMismatch:
            return "Try again downloads a fresh copy."
        case .installerFailed:
            return "Try again runs just this step again."
        case .signInCancelled, .signInFailed:
            return "Try again opens sign-in when you're ready."
        case .permissionDenied:
            return "Check that your account can write to your home folder. Try again picks up where it left off."
        case .serviceNotStarted:
            return "Try again starts it again."
        case .gitUnavailable:
            return "Reinstall Relay Runner, which brings its own Git, then try again."
        case .componentMissing:
            return "Reinstall Relay Runner, then try again."
        case .unknown:
            return "Try again picks up where it left off."
        }
    }
}

struct SetupFailure: Equatable {
    let item: SetupItemID
    let reason: SetupFailureReason

    static let markerPrefix = "RELAY_ERROR:"

    /// Items a failure may name. Anything else is reported as `.setup`, so
    /// only these reach the support journal.
    static let knownItems: Set<SetupItemID> = [
        .setup, .git, .voiceModel, .speechModel, .providerCLI, .providerSignIn, .orchestrator, .relayTools,
    ]

    init(item: SetupItemID, reason: SetupFailureReason) {
        self.item = Self.knownItems.contains(item) ? item : .setup
        self.reason = reason
    }

    /// Parses one `RELAY_ERROR:<item>:<reason>` output line. An unknown item
    /// or reason still yields a failure, reported generically.
    static func parse(_ line: String) -> SetupFailure? {
        guard line.hasPrefix(markerPrefix) else { return nil }
        let fields = line.dropFirst(markerPrefix.count)
            .split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.count == 2 else { return nil }
        return SetupFailure(
            item: SetupItemID(rawValue: fields[0]),
            reason: SetupFailureReason(rawValue: fields[1]) ?? .unknown
        )
    }

    /// An item the readiness model still finds unready after setup ran, as
    /// the failure the app reports for it.
    static func unready(_ item: SetupItemID) -> SetupFailure {
        switch item {
        case .git: return SetupFailure(item: item, reason: .gitUnavailable)
        case .providerCLI: return SetupFailure(item: item, reason: .installerFailed)
        case .orchestrator: return SetupFailure(item: item, reason: .serviceNotStarted)
        default: return SetupFailure(item: item, reason: .unknown)
        }
    }

    /// The step, named the way the person sees it.
    func subject(providerName: String? = nil) -> String {
        switch item {
        case .voiceModel: return "The voice download"
        case .speechModel: return "The speech recognition download"
        case .providerCLI: return providerName.map { "The \($0) install" } ?? "The coding agent install"
        case .providerSignIn: return providerName.map { "\($0) sign-in" } ?? "Sign-in"
        case .orchestrator: return "The Relay background service"
        case .git: return "Setting up Git"
        case .relayTools: return "Setting up Relay's agent tools"
        default: return "Setup"
        }
    }

    /// For example: "The voice download stopped: no internet. Check your
    /// connection. Try again picks up where it left off." A `detail`
    /// sentence, such as the space a download needs, goes before the remedy.
    func message(providerName: String? = nil, detail: String? = nil) -> String {
        let detail = detail.map { " \($0)" } ?? ""
        return "\(subject(providerName: providerName)) stopped: \(reason.cause).\(detail) \(reason.remedy)"
    }

    /// Allowlisted support-journal attributes.
    var diagnosticAttributes: [String: String] {
        ["error_code": reason.rawValue, "setup_item": item.rawValue]
    }
}

// MARK: - In-app downloads

extension SetupFailure {
    /// RR-571: a failed voice model download (RR-570's in-app downloader).
    init(voiceModelDownload error: Error) {
        self.init(item: .voiceModel, reason: SetupFailureReason(downloadError: error))
    }

    /// RR-572: a failed install of the chosen provider's CLI. Download,
    /// network and file errors keep their own cause.
    init(providerInstall error: Error) {
        let reason: SetupFailureReason
        switch error as? ProviderCLIInstallError {
        case .release: reason = .serverUnavailable
        // The download is removed, so Try again fetches a fresh copy.
        case .unsigned: reason = .checksumMismatch
        case .setupFailed, .unverified: reason = .installerFailed
        case .missingTool: reason = .componentMissing
        case nil: reason = SetupFailureReason(downloadError: error)
        }
        self.init(item: .providerCLI, reason: reason)
    }

    /// The sizes behind a full disk, which the generic copy can't state.
    static func downloadDetail(_ error: Error) -> String? {
        guard case .insufficientDisk(let needed, let available) = error as? RelayDownloadError else { return nil }
        return "It needs \(RelayDownloadError.size(needed)) free, and this Mac has \(RelayDownloadError.size(available))."
    }
}

extension SetupFailureReason {
    /// Why a download stopped: a `RelayDownloadError`, or the URL or file
    /// error underneath one.
    init(downloadError error: Error) {
        switch error as? RelayDownloadError {
        case .insufficientDisk: self = .diskFull
        case .checksumMismatch: self = .checksumMismatch
        case .server(_, let status): self = Self.proxyStatuses.contains(status) ? .proxyBlocked : .serverUnavailable
        case .network(_, _, let reason): self = reason
        case nil: self = Self.classify(error as NSError)
        }
    }

    /// Forbidden, proxy authentication and blocked for legal reasons: what a
    /// filtering proxy answers, not the download server.
    private static let proxyStatuses: Set<Int> = [403, 407, 451]

    private static func classify(_ error: NSError) -> SetupFailureReason {
        switch error.domain {
        case NSURLErrorDomain:
            switch URLError.Code(rawValue: error.code) {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
                 .dnsLookupFailed, .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff,
                 .callIsActive:
                return .noNetwork
            // A certificate or TLS failure usually means a proxy intercepting.
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
                 .clientCertificateRejected, .clientCertificateRequired,
                 .userAuthenticationRequired:
                return .proxyBlocked
            case .badServerResponse, .cannotParseResponse, .zeroByteResource, .resourceUnavailable:
                return .serverUnavailable
            case .cannotCreateFile, .cannotOpenFile, .cannotWriteToFile, .noPermissionsToReadFile:
                return .permissionDenied
            default:
                break
            }
        // kCFErrorHTTPProxyConnectionFailure through
        // kCFStreamErrorHTTPSProxyFailureUnexpectedResponseToCONNECTMethod.
        case String(kCFErrorDomainCFNetwork) where (306...311).contains(error.code):
            return .proxyBlocked
        case NSPOSIXErrorDomain:
            switch POSIXErrorCode(rawValue: Int32(error.code)) {
            case .ENOSPC, .EDQUOT: return .diskFull
            case .EACCES, .EPERM, .EROFS: return .permissionDenied
            default: break
            }
        case NSCocoaErrorDomain:
            switch CocoaError.Code(rawValue: error.code) {
            case .fileWriteOutOfSpace: return .diskFull
            case .fileWriteNoPermission, .fileWriteVolumeReadOnly, .fileReadNoPermission: return .permissionDenied
            default: break
            }
        default:
            break
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return classify(underlying)
        }
        return .unknown
    }
}
