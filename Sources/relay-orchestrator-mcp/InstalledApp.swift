import Foundation

/// RR-574: a standard account installs Relay Runner to ~/Applications, so the
/// instructions name the helpers of the copy this server ships in.
enum InstalledApp {
    static let documentedBundle = "/Applications/Relay Runner.app"

    /// The `.app` whose `Contents/MacOS` holds `executable`.
    static func bundle(containing executable: String) -> String? {
        guard let range = executable.range(of: ".app/Contents/MacOS/", options: .backwards) else { return nil }
        return String(executable[..<executable.index(range.lowerBound, offsetBy: ".app".count)])
    }

    static let bundlePath: String? = Bundle.main.executableURL
        .flatMap { bundle(containing: $0.resolvingSymlinksInPath().path) }

    /// `text` naming this copy instead of `/Applications/Relay Runner.app`.
    static func localize(_ text: String, bundle: String? = bundlePath) -> String {
        guard let bundle, bundle != documentedBundle else { return text }
        return text.replacingOccurrences(of: documentedBundle, with: bundle)
    }
}
