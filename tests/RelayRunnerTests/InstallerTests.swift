import XCTest
@testable import relay_runner

final class InstallerTests: XCTestCase {
    func testInstallerContextOnlyTriggersForDmgOrTranslocatedRelayRunnerApp() {
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)

        XCTAssertTrue(RelayInstallerContext.shouldInstall(
            from: URL(fileURLWithPath: "/Volumes/Relay Runner Install/Relay Runner.app", isDirectory: true),
            applicationsURL: applications
        ))
        XCTAssertTrue(RelayInstallerContext.shouldInstall(
            from: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/Relay Runner.app", isDirectory: true),
            applicationsURL: applications
        ))
        XCTAssertFalse(RelayInstallerContext.shouldInstall(
            from: URL(fileURLWithPath: "/Applications/Relay Runner.app", isDirectory: true),
            applicationsURL: applications
        ))
        XCTAssertFalse(RelayInstallerContext.shouldInstall(
            from: URL(fileURLWithPath: "/Users/example/Downloads/Relay Runner.app", isDirectory: true),
            applicationsURL: applications
        ))
        XCTAssertFalse(RelayInstallerContext.shouldInstall(
            from: URL(fileURLWithPath: "/Volumes/Install Relay Runner/Other.app", isDirectory: true),
            applicationsURL: applications
        ))
    }

    func testStandardAccountInstallsToUserApplicationsWhenApplicationsIsNotWritable() {
        let system = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let user = URL(fileURLWithPath: "/Users/standard/Applications", isDirectory: true)

        XCTAssertEqual(
            RelayInstallerContext.installDirectory(system: system, user: user, isWritable: { _ in true }),
            system
        )
        XCTAssertEqual(
            RelayInstallerContext.installDirectory(system: system, user: user, isWritable: { _ in false }),
            user
        )

        let dmg = URL(fileURLWithPath: "/Volumes/Relay Runner/Relay Runner.app", isDirectory: true)
        let context = RelayInstallerContext.current(bundleURL: dmg, applicationsURL: user)
        XCTAssertEqual(context?.installedBundleURL.path, "/Users/standard/Applications/Relay Runner.app")
        XCTAssertEqual(context?.applicationsDisplayName, "your Applications folder")
        XCTAssertEqual(
            RelayInstallerContext(sourceBundleURL: dmg, applicationsURL: system).applicationsDisplayName,
            "Applications"
        )
        // The relaunched ~/Applications copy is the real app, not another installer.
        XCTAssertNil(RelayInstallerContext.current(
            bundleURL: user.appendingPathComponent("Relay Runner.app", isDirectory: true),
            applicationsURL: user
        ))
    }

    func testInstalledCopyIsRecognisedInEitherApplicationsFolder() {
        let system = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let user = URL(fileURLWithPath: "/Users/standard/Applications", isDirectory: true)
        let directories = [system, user]

        XCTAssertTrue(RelayInstallerContext.isInstalledCopy(
            system.appendingPathComponent("Relay Runner.app"), directories: directories))
        XCTAssertTrue(RelayInstallerContext.isInstalledCopy(
            user.appendingPathComponent("Relay Runner.app"), directories: directories))
        XCTAssertFalse(RelayInstallerContext.isInstalledCopy(
            URL(fileURLWithPath: "/Users/standard/Downloads/Relay Runner.app"), directories: directories))
        XCTAssertFalse(RelayInstallerContext.isInstalledCopy(
            user.appendingPathComponent("Other.app"), directories: directories))
        XCTAssertTrue(RelayInstallerContext.installDirectories.contains(
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)))
    }

    func testInstallCreatesMissingUserApplicationsFolder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayInstallerTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("Relay Runner.app", isDirectory: true)
        let userApplications = root.appendingPathComponent("home/Applications", isDirectory: true)
        let destination = userApplications.appendingPathComponent("Relay Runner.app", isDirectory: true)
        try writeBundle(source, marker: "new")

        try RelayBundleInstaller.install(from: source, to: destination) { _ in }

        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8),
            "new"
        )
    }

    func testInstallRefreshesExistingBundleInApplicationsDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayInstallerTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("Relay Runner.app", isDirectory: true)
        let applications = root.appendingPathComponent("Applications", isDirectory: true)
        let destination = applications.appendingPathComponent("Relay Runner.app", isDirectory: true)
        try writeBundle(source, marker: "new")
        try writeBundle(destination, marker: "old")

        var progressFractions: [Double] = []
        try RelayBundleInstaller.install(from: source, to: destination) { progress in
            progressFractions.append(progress.fractionCompleted)
        }

        let marker = try String(
            contentsOf: destination.appendingPathComponent("Contents/Resources/marker.txt"),
            encoding: .utf8
        )
        XCTAssertEqual(marker, "new")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: applications.path)
            .filter { $0.hasPrefix(".Relay Runner.app.installing-") }
        XCTAssertEqual(leftovers, [])
        XCTAssertEqual(progressFractions.last, 1.0)
    }

    func testInstallerKeepsProgressVisibleForAtLeastThreeSeconds() {
        let startedAt = Date(timeIntervalSinceReferenceDate: 1_000)

        XCTAssertEqual(
            RelayInstallerLaunch.remainingDelay(
                startedAt: startedAt,
                now: startedAt.addingTimeInterval(1.2)
            ),
            1.8,
            accuracy: 0.001
        )
        XCTAssertEqual(
            RelayInstallerLaunch.remainingDelay(
                startedAt: startedAt,
                now: startedAt.addingTimeInterval(3.5)
            ),
            0,
            accuracy: 0.001
        )
    }

    func testInstallerLaunchForcesInstalledBundleInsteadOfRunningInstallerCopy() {
        let configuration = RelayInstallerLaunch.openConfiguration()

        XCTAssertTrue(configuration.activates)
        XCTAssertTrue(configuration.createsNewApplicationInstance)
        XCTAssertFalse(configuration.allowsRunningApplicationSubstitution)
    }

    private func writeBundle(_ url: URL, marker: String) throws {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: resources.appendingPathComponent("marker.txt"))
        try Data("#!/bin/sh\n".utf8).write(to: macOS.appendingPathComponent("relay-runner"))
    }
}
