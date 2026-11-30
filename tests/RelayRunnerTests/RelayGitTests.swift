import XCTest
@testable import relay_runner

/// RR-569: the app's Git resolver, against Macs on paper. Each records every
/// program the resolver started, so a test can prove Apple's /usr/bin/git
/// launcher, which opens the developer-tools dialog, never ran.
final class RelayGitTests: XCTestCase {
    private static let bundled = "/Applications/Relay Runner.app/Contents/Resources/git/bin/git"
    private static let cltGit = "/Library/Developer/CommandLineTools/usr/bin/git"
    private static let guiPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    private final class FakeMac {
        var environment: [String: String] = [:]
        var executables: Set<String> = []
        var links: [String: String] = [:]
        var versions: [String: [Int]] = [:]
        var developer: String?
        var bundledGit: String?
        var ran: [String] = []

        func git(_ path: String, _ version: [Int]) {
            executables.insert(path)
            versions[path] = version
        }

        func launcher() { executables.insert(RelayGit.appleLauncher) }

        func bundle() {
            bundledGit = RelayGitTests.bundled
            executables.insert(RelayGitTests.bundled)
        }

        var host: RelayGit.Host {
            RelayGit.Host(
                environment: environment,
                bundledGit: bundledGit,
                isExecutable: { [unowned self] in executables.contains($0) },
                canonical: { [unowned self] path in
                    let target = links[path] ?? path
                    return executables.contains(target) ? target : nil
                },
                developerDirectory: { [unowned self] in
                    ran.append("xcode-select -p")
                    return developer
                },
                version: { [unowned self] git in
                    ran.append("\(git) --version")
                    XCTAssertNotEqual(git, RelayGit.appleLauncher, "ran Apple's launcher")
                    return versions[git]
                }
            )
        }
    }

    func testABaseMacUsesRelaysGitAndNeverRunsTheLauncher() {
        let mac = FakeMac()
        mac.environment["PATH"] = Self.guiPath
        mac.launcher()
        mac.bundle()

        let git = RelayGit.resolve(mac.host)

        XCTAssertEqual(git, RelayGit(path: Self.bundled, source: .relay))
        XCTAssertEqual(mac.ran, ["xcode-select -p"])
        XCTAssertEqual(git?.pathEntry, "/Applications/Relay Runner.app/Contents/Resources/git/bin")
    }

    func testTheLauncherCountsOnlyThroughADeveloperFolderWithGit() {
        let mac = FakeMac()
        mac.environment["PATH"] = Self.guiPath
        mac.launcher()
        mac.git(Self.cltGit, [2, 39, 5])
        mac.developer = "/Library/Developer/CommandLineTools"
        mac.bundle()
        XCTAssertEqual(RelayGit.resolve(mac.host), RelayGit(path: Self.cltGit, source: .user))
        XCTAssertEqual(mac.ran, ["xcode-select -p", "\(Self.cltGit) --version"])

        // xcode-select names a folder whose Git is gone: still Apple's stub.
        let stale = FakeMac()
        stale.environment["PATH"] = Self.guiPath
        stale.launcher()
        stale.developer = "/Applications/Xcode.app/Contents/Developer"
        stale.bundle()
        XCTAssertEqual(RelayGit.resolve(stale.host), RelayGit(path: Self.bundled, source: .relay))
    }

    func testALinkToTheLauncherIsTheLauncher() {
        let mac = FakeMac()
        mac.environment["PATH"] = "/usr/local/bin:/usr/bin"
        mac.launcher()
        mac.executables.insert("/usr/local/bin/git")
        mac.links["/usr/local/bin/git"] = RelayGit.appleLauncher
        mac.bundle()
        XCTAssertEqual(RelayGit.resolve(mac.host)?.source, .relay)
        XCTAssertEqual(mac.ran, ["xcode-select -p"])
    }

    func testTheUsersGitComesFirstInPathOrderThenHomebrew() {
        let mac = FakeMac()
        mac.environment["PATH"] = "/Users/me/bin:/usr/bin"
        mac.git("/Users/me/bin/git", [2, 50, 0])
        mac.git("/opt/homebrew/bin/git", [2, 56, 1])
        mac.bundle()
        XCTAssertEqual(RelayGit.resolve(mac.host), RelayGit(path: "/Users/me/bin/git", source: .user))

        let homebrew = FakeMac()
        homebrew.environment["PATH"] = Self.guiPath
        homebrew.launcher()
        homebrew.git("/opt/homebrew/bin/git", [2, 56, 1])
        homebrew.bundle()
        let git = RelayGit.resolve(homebrew.host)
        XCTAssertEqual(git, RelayGit(path: "/opt/homebrew/bin/git", source: .user))
        XCTAssertNil(git?.pathEntry, "the user's Git leaves PATH alone")
    }

    func testAGitTooOldOrBrokenIsPassedOverForRelays() {
        let mac = FakeMac()
        mac.environment["PATH"] = "/usr/local/bin:/usr/bin"
        mac.git("/usr/local/bin/git", [2, 30, 9])
        mac.executables.insert("/opt/homebrew/bin/git") // answers nothing
        mac.bundle()
        XCTAssertEqual(RelayGit.resolve(mac.host)?.source, .relay)
        XCTAssertTrue(mac.ran.contains("/usr/local/bin/git --version"))
        XCTAssertTrue(RelayGit.isAtLeastMinimum([2, 31, 0]))
        XCTAssertFalse(RelayGit.isAtLeastMinimum([2, 30, 9]))
    }

    func testRelaysGitOnPathIsStillRelaysAndStillLast() {
        let mac = FakeMac()
        mac.environment["PATH"] = "/Applications/Relay Runner.app/Contents/Resources/git/bin:/opt/homebrew/bin"
        mac.git("/opt/homebrew/bin/git", [2, 56, 1])
        mac.bundle()
        XCTAssertEqual(RelayGit.resolve(mac.host), RelayGit(path: "/opt/homebrew/bin/git", source: .user))
        XCTAssertFalse(mac.ran.contains { $0.hasPrefix("/Applications/") })
    }

    func testAParentsChoiceIsTrustedWithoutProbing() {
        let mac = FakeMac()
        mac.environment = ["RELAY_GIT": Self.bundled, "PATH": "/opt/homebrew/bin"]
        mac.git("/opt/homebrew/bin/git", [2, 56, 1])
        mac.bundle()
        XCTAssertEqual(RelayGit.resolve(mac.host), RelayGit(path: Self.bundled, source: .relay))
        XCTAssertTrue(mac.ran.isEmpty)

        // The launcher handed down is still only the developer folder's Git.
        let launcher = FakeMac()
        launcher.environment = ["RELAY_GIT": RelayGit.appleLauncher, "PATH": Self.guiPath]
        launcher.launcher()
        launcher.bundle()
        XCTAssertEqual(RelayGit.resolve(launcher.host)?.source, .relay)
    }

    func testTheHarnessOverridesStandInForABaseMac() {
        let mac = FakeMac()
        mac.environment = [
            "PATH": "/tmp/stubs:/usr/bin",
            "RELAY_GIT_SEARCH_PATH": "/usr/bin",
            "RELAY_BUNDLED_GIT": "/tmp/relay-git/bin/git",
        ]
        mac.git("/tmp/stubs/git", [9, 9, 9])
        mac.git("/tmp/relay-git/bin/git", [2, 56, 1])
        mac.launcher()
        XCTAssertEqual(RelayGit.resolve(mac.host), RelayGit(path: "/tmp/relay-git/bin/git", source: .relay))
        XCTAssertEqual(mac.ran, ["xcode-select -p"])
    }

    func testNothingUsableResolvesToNothing() {
        let mac = FakeMac()
        mac.environment["PATH"] = Self.guiPath
        mac.launcher()
        XCTAssertNil(RelayGit.resolve(mac.host))
        XCTAssertEqual(mac.ran, ["xcode-select -p"])
    }

    func testVersionsParseFromEachKindOfGit() {
        XCTAssertEqual(RelayGit.parseVersion("git version 2.39.5 (Apple Git-154)\n"), [2, 39, 5])
        XCTAssertEqual(RelayGit.parseVersion("git version 2.56.1"), [2, 56, 1])
        XCTAssertEqual(RelayGit.parseVersion("git version 2.45.2.windows.1"), [2, 45, 2])
        XCTAssertEqual(RelayGit.parseVersion("git version 3.0"), [3, 0, 0])
        XCTAssertNil(RelayGit.parseVersion("xcode-select: note: No developer tools were found"))
    }

    func testOnlyRelaysGitGoesFirstOnASessionsPath() throws {
        let relay = RelayGit(path: Self.bundled, source: .relay)
        let entry = try XCTUnwrap(relay.pathEntry)
        XCTAssertEqual(RelayGit.pathWithEntry(entry, Self.guiPath), "\(entry):\(Self.guiPath)")
        XCTAssertEqual(RelayGit.pathWithEntry(entry, "\(entry):\(Self.guiPath)"), "\(entry):\(Self.guiPath)")

        let lines = RelayGit.sessionEnvironment(relay)
        XCTAssertTrue(lines.contains("export RELAY_GIT='\(Self.bundled)'"))
        XCTAssertTrue(lines.contains("export PATH='\(entry)'\":$PATH\""))
        XCTAssertEqual(
            RelayGit.sessionEnvironment(RelayGit(path: Self.cltGit, source: .user)),
            "export RELAY_GIT='\(Self.cltGit)'"
        )
        XCTAssertEqual(RelayGit.sessionEnvironment(nil), "unset RELAY_GIT")
    }

    /// The session lines run in bash: after the profile, `git` by name is
    /// Relay's even when a stand-in for Apple's launcher is first on PATH.
    func testTheSessionLinesPutRelaysGitAheadOfTheLauncherInBash() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("relay-git-session-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let relayBin = root.appendingPathComponent("Relay Runner.app/Contents/Resources/git/bin", isDirectory: true)
        let stubs = root.appendingPathComponent("stubs", isDirectory: true)
        for folder in [relayBin, stubs] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for (folder, name) in [(relayBin, "relay"), (stubs, "stub")] {
            let git = folder.appendingPathComponent("git")
            try Data("#!/bin/sh\necho \(name)\n".utf8).write(to: git)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git.path)
        }
        let relay = RelayGit(path: relayBin.appendingPathComponent("git").path, source: .relay)
        let script = """
        export PATH=\(ProcessManager.shellQuoted(stubs.path)):/usr/bin:/bin
        \(RelayGit.sessionEnvironment(relay))
        \(RelayGit.sessionEnvironment(relay))
        printf '%s|%s|' "$(git)" "$RELAY_GIT"
        printf '%s' "$PATH" | tr ':' '\\n' | grep -c 'Resources/git/bin'
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(text.trimmingCharacters(in: .whitespacesAndNewlines), "relay|\(relay.path)|1")
    }
}
