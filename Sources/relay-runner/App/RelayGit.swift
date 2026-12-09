import Foundation

/// RR-569: the one Git Relay Runner runs. On a Mac without Apple's command
/// line developer tools `/usr/bin/git` is a launcher that opens the install
/// dialog and fails, so Relay never runs it there. The order matches the Rust
/// resolver (`rust/relay-artifacts/src/git/resolve.rs`, also behind
/// `relay-rs git-path` for the scripts):
///
/// 1. `RELAY_GIT`, a Git a parent process already chose, when it can run.
/// 2. The user's own Git at or above `minimumVersion`: each `git` on
///    `RELAY_GIT_SEARCH_PATH`, or else on PATH and then in Homebrew's and
///    /usr/local's bin folders. Apple's launcher counts only when
///    `xcode-select -p` names a developer folder holding a real Git, and that
///    Git runs instead.
/// 3. Relay's own Git in `Contents/Resources/git` (`RELAY_BUNDLED_GIT` names
///    another copy, for tests and source builds).
///
/// With none of them, nothing runs: `executableURL()` throws instead.
struct RelayGit: Equatable, Sendable {
    enum Source: String, Sendable {
        case user
        case relay
    }

    /// `rev-parse --path-format=absolute` is 2.31.
    static let minimumVersion = [2, 31, 0]
    static let appleLauncher = "/usr/bin/git"
    static let extraDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]

    let path: String
    let source: Source

    /// The folder to put first on PATH so `git` by name finds this Git. Only
    /// Relay's own: its folder holds nothing but Git, where the user's may be
    /// /usr/bin or the developer tools' bin with many other tools.
    var pathEntry: String? {
        source == .relay ? (path as NSString).deletingLastPathComponent : nil
    }

    enum Failure: LocalizedError, Equatable {
        case unavailable

        var errorDescription: String? {
            "Relay Runner has no Git to run: its own copy is missing and this Mac has no other usable Git. Reinstall Relay Runner."
        }
    }

    /// What resolving reads, so tests can stand in for a Mac.
    struct Host {
        var environment: [String: String]
        /// Relay's own Git in this app, when it has one.
        var bundledGit: String?
        var isExecutable: (String) -> Bool
        /// The path with symlinks resolved, when it exists.
        var canonical: (String) -> String?
        /// `DEVELOPER_DIR`, else `xcode-select -p`.
        var developerDirectory: () -> String?
        /// `<git> --version`, parsed.
        var version: (String) -> [Int]?
    }

    /// `git version 2.39.5 (Apple Git-154)` → `[2, 39, 5]`.
    static func parseVersion(_ text: String) -> [Int]? {
        let prefix = "git version "
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix) else { return nil }
        let number = trimmed.dropFirst(prefix.count).prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
        let parts = number.split(separator: ".").prefix(3).compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        return Array((parts + [0, 0]).prefix(3))
    }

    static func isAtLeastMinimum(_ version: [Int]) -> Bool {
        version.lexicographicallyPrecedes(minimumVersion) == false
    }

    static func resolve(_ host: Host) -> RelayGit? {
        func nonEmpty(_ key: String) -> String? {
            guard let value = host.environment[key], !value.isEmpty else { return nil }
            return value
        }
        let bundled = nonEmpty("RELAY_BUNDLED_GIT") ?? host.bundledGit
        let bundledReal = bundled.flatMap(host.canonical)
        var developer: String??

        // The Git to run for a candidate without starting Apple's launcher.
        func runnable(_ candidate: String, real: String) -> String? {
            guard real == appleLauncher else { return candidate }
            if developer == nil { developer = .some(host.developerDirectory()) }
            guard let folder = developer ?? nil else { return nil }
            let git = (folder as NSString).appendingPathComponent("usr/bin/git")
            return host.isExecutable(git) ? git : nil
        }

        if let chosen = nonEmpty("RELAY_GIT"), host.isExecutable(chosen),
           let real = host.canonical(chosen), let path = runnable(chosen, real: real) {
            return RelayGit(path: path, source: real == bundledReal ? .relay : .user)
        }

        let directories: [String]
        if let search = nonEmpty("RELAY_GIT_SEARCH_PATH") {
            directories = search.components(separatedBy: ":")
        } else {
            directories = (host.environment["PATH"] ?? "").components(separatedBy: ":") + extraDirectories
        }
        var seen = Set<String>()
        for directory in directories where !directory.isEmpty {
            let candidate = (directory as NSString).appendingPathComponent("git")
            guard host.isExecutable(candidate), let real = host.canonical(candidate),
                  seen.insert(real).inserted else { continue }
            // Relay's own copy comes last, after every Git of the user's.
            if real == bundledReal { continue }
            guard let path = runnable(candidate, real: real),
                  let version = host.version(path), isAtLeastMinimum(version) else { continue }
            return RelayGit(path: path, source: .user)
        }

        if let bundled, host.isExecutable(bundled) {
            return RelayGit(path: bundled, source: .relay)
        }
        return nil
    }

    // MARK: - This Mac

    static var bundledGitPath: String? {
        Bundle.main.resourceURL?.appendingPathComponent("git/bin/git").path
    }

    static var systemHost: Host {
        Host(
            environment: ProcessInfo.processInfo.environment,
            bundledGit: bundledGitPath,
            isExecutable: { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                    && !isDirectory.boolValue
                    && FileManager.default.isExecutableFile(atPath: path)
            },
            canonical: { path in
                guard FileManager.default.fileExists(atPath: path) else { return nil }
                return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            },
            developerDirectory: {
                let environment = ProcessInfo.processInfo.environment
                if let folder = environment["DEVELOPER_DIR"], !folder.isEmpty { return folder }
                let tool = environment["RELAY_XCODE_SELECT"].flatMap { $0.isEmpty ? nil : $0 }
                    ?? "/usr/bin/xcode-select"
                let folder = probe(tool, ["-p"])?.trimmingCharacters(in: .whitespacesAndNewlines)
                return folder?.isEmpty == false ? folder : nil
            },
            version: { git in probe(git, ["--version"]).flatMap(parseVersion) }
        )
    }

    /// One short answer from a tool, or nil when it fails or hangs.
    private static func probe(_ tool: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return nil }
        // Both answers are one short line, well inside a pipe's buffer.
        if finished.wait(timeout: .now() + 10) == .timedOut {
            process.terminate()
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    private static let lock = NSLock()
    private static var cached: RelayGit?
    private static var checkedAt: Date?

    /// The Git this app runs, resolved once and checked again only when it
    /// has gone. Finding none is remembered for a few seconds so callers do
    /// not probe in a loop.
    static func current(host: () -> Host = { systemHost }, now: Date = Date()) -> RelayGit? {
        lock.lock()
        defer { lock.unlock() }
        if let cached, FileManager.default.isExecutableFile(atPath: cached.path) { return cached }
        if cached == nil, let checkedAt, now.timeIntervalSince(checkedAt) < 10 { return nil }
        cached = resolve(host())
        checkedAt = now
        return cached
    }

    /// RR-622: whether a Git is available, remembered for the main thread.
    /// `current()` can spend 10 s on each probe of a Mac without Git, and
    /// holds its lock while it does, so the main thread reads the last answer
    /// here and the next check runs in the background.
    final class AvailabilityCache: @unchecked Sendable {
        private let lock = NSLock()
        private var known: Bool?
        private var checking = false

        func record(_ available: Bool) {
            lock.lock()
            known = available
            lock.unlock()
        }

        /// The last answer, and a fresh check started unless one is running.
        /// Before any check has finished the answer is yes: the caller's own
        /// Git call then fails cleanly when there is none.
        func value(
            check: @escaping () -> Bool,
            queue: DispatchQueue = .global(qos: .utility)
        ) -> Bool {
            lock.lock()
            let answer = known ?? true
            let starts = !checking
            checking = true
            lock.unlock()
            if starts {
                queue.async {
                    let available = check()
                    self.lock.lock()
                    self.known = available
                    self.checking = false
                    self.lock.unlock()
                }
            }
            return answer
        }
    }

    static let availability = AvailabilityCache()

    /// RR-622: for the main thread. Never probes and never waits on a probe.
    static func isAvailableWithoutBlocking() -> Bool {
        availability.value(check: { current() != nil })
    }

    /// The Git to start, or `Failure.unavailable` with nothing started.
    static func executableURL() throws -> URL {
        guard let git = current() else { throw Failure.unavailable }
        return URL(fileURLWithPath: git.path)
    }

    /// At launch, before anything starts a process: every child of the app
    /// (setup, sessions, helpers and the providers they run) inherits
    /// `RELAY_GIT`, and PATH with Relay's Git first when that is the one, so
    /// a `git` by name never reaches Apple's launcher.
    static func prepareProcessEnvironment() {
        let resolved = current()
        availability.record(resolved != nil)
        guard let git = resolved else {
            unsetenv("RELAY_GIT")
            return
        }
        setenv("RELAY_GIT", git.path, 1)
        if let entry = git.pathEntry {
            let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
            setenv("PATH", pathWithEntry(entry, path), 1)
        }
    }

    /// `path` with `entry` first, unless it already is.
    static func pathWithEntry(_ entry: String, _ path: String) -> String {
        if path.components(separatedBy: ":").first == entry { return path }
        return path.isEmpty ? entry : "\(entry):\(path)"
    }

    /// Launch-script lines for a provider session: its profile may have reset
    /// PATH, so Relay's Git goes first again after it. The user's own Git
    /// leaves the session's PATH as their profile made it.
    static func sessionEnvironment(_ git: RelayGit?) -> String {
        guard let git else { return "unset RELAY_GIT" }
        var lines = ["export RELAY_GIT=\(ProcessManager.shellQuoted(git.path))"]
        if let entry = git.pathEntry {
            let quoted = ProcessManager.shellQuoted(entry)
            lines.append("case \"$PATH\" in \(quoted)|\(quoted):*) ;; *) export PATH=\(quoted)\":$PATH\" ;; esac")
        }
        return lines.joined(separator: "\n")
    }
}
