import Foundation

struct RelayInstallerContext {
    static let appName = "Relay Runner"
    static let bundleName = "\(appName).app"
    static let systemApplicationsURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

    /// `~/Applications`: where a standard (non-admin) account installs, since
    /// only administrators can write to `/Applications`.
    static var userApplicationsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
    }

    /// The folders an installed copy of Relay Runner lives in.
    static var installDirectories: [URL] {
        [systemApplicationsURL, userApplicationsURL]
    }

    let sourceBundleURL: URL
    let applicationsURL: URL

    var installedBundleURL: URL {
        applicationsURL.appendingPathComponent(Self.bundleName, isDirectory: true)
    }

    /// What the installer calls the destination folder.
    var applicationsDisplayName: String {
        Self.normalizedPath(applicationsURL) == Self.normalizedPath(Self.systemApplicationsURL)
            ? "Applications"
            : "your Applications folder"
    }

    static func current(
        bundleURL: URL = Bundle.main.bundleURL,
        applicationsURL: URL = installDirectory()
    ) -> RelayInstallerContext? {
        shouldInstall(from: bundleURL, applicationsURL: applicationsURL)
            ? RelayInstallerContext(sourceBundleURL: bundleURL, applicationsURL: applicationsURL)
            : nil
    }

    /// `/Applications` when this account can write to it, otherwise
    /// `~/Applications`. The installer copies without elevation, so a standard
    /// account gets its own copy instead of a failed install.
    static func installDirectory(
        system: URL = systemApplicationsURL,
        user: URL = userApplicationsURL,
        isWritable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) }
    ) -> URL {
        isWritable(system.path) ? system : user
    }

    static func shouldInstall(from bundleURL: URL, applicationsURL: URL) -> Bool {
        guard bundleURL.pathExtension == "app",
              bundleURL.lastPathComponent == bundleName else {
            return false
        }

        let source = normalizedPath(bundleURL)
        let installed = normalizedPath(
            applicationsURL.appendingPathComponent(bundleName, isDirectory: true)
        )
        guard source != installed else { return false }

        return source.hasPrefix("/Volumes/") || source.contains("/AppTranslocation/")
    }

    /// True for `Relay Runner.app` directly inside one of `directories`.
    static func isInstalledCopy(_ bundleURL: URL, directories: [URL] = installDirectories) -> Bool {
        guard bundleURL.pathExtension == "app", bundleURL.lastPathComponent == bundleName else {
            return false
        }
        let bundle = normalizedPath(bundleURL)
        return directories.contains {
            normalizedPath($0.appendingPathComponent(bundleName, isDirectory: true)) == bundle
        }
    }

    private static func normalizedPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
