import Foundation

enum ProjectRegistrationDuplicate: Equatable {
    case exactPath(existingProjectID: String)
    case fileResource(existingProjectID: String)
    case gitCommonDirectory(existingProjectID: String)
    case projectID(existingProjectID: String)

    var existingProjectID: String {
        switch self {
        case .exactPath(let projectID),
             .fileResource(let projectID),
             .gitCommonDirectory(let projectID),
             .projectID(let projectID):
            return projectID
        }
    }
}

struct ProjectRegistrationCandidate: Equatable {
    let selectedPath: URL
    let repoPath: URL
    let fileResourceIdentifier: String?
    let gitCommonDirectoryFingerprint: String
    let committedProjectID: String?
    let isUserWorktree: Bool
    let duplicates: [ProjectRegistrationDuplicate]
}

struct ProjectRegistrationValidator {
    enum ValidationError: Error, CustomStringConvertible, Equatable {
        case pathUnavailable(String)
        case notGitRepository(String)
        case bareRepository(String)
        case relayWorkerWorktree(String)

        var description: String {
            switch self {
            case .pathUnavailable(let path):
                return "project path is unavailable: \(path)"
            case .notGitRepository(let path):
                return "project path is not a Git worktree: \(path)"
            case .bareRepository(let path):
                return "bare repositories cannot be registered as active projects: \(path)"
            case .relayWorkerWorktree(let path):
                return "Relay-created worker worktrees cannot be registered: \(path)"
            }
        }
    }

    private let relayWorktreeRoots: [URL]
    private let committedProjectIDReader: ((URL) -> String?)?

    init(
        relayWorktreeRoots: [URL] = ProjectRegistrationValidator.defaultRelayWorktreeRoots(),
        committedProjectIDReader: ((URL) -> String?)? = nil
    ) {
        self.relayWorktreeRoots = relayWorktreeRoots.map {
            $0.standardizedFileURL.resolvingSymlinksInPath()
        }
        self.committedProjectIDReader = committedProjectIDReader
    }

    func validate(
        selectedURL: URL,
        existingProjects: [RegisteredProjectV2]
    ) throws -> ProjectRegistrationCandidate {
        let selectedPath = selectedURL.standardizedFileURL
        let canonicalSelection = selectedPath.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: canonicalSelection.path,
            isDirectory: &isDirectory
        ), isDirectory.boolValue else {
            throw ValidationError.pathUnavailable(selectedPath.path)
        }

        let bareResult = try runGit(["rev-parse", "--is-bare-repository"], in: canonicalSelection)
        guard bareResult.status == 0 else {
            throw ValidationError.notGitRepository(selectedPath.path)
        }
        guard bareResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines) != "true" else {
            throw ValidationError.bareRepository(selectedPath.path)
        }

        let topLevelResult = try runGit(["rev-parse", "--show-toplevel"], in: canonicalSelection)
        guard topLevelResult.status == 0 else {
            throw ValidationError.notGitRepository(selectedPath.path)
        }
        let topLevelPath = topLevelResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topLevelPath.isEmpty else {
            throw ValidationError.notGitRepository(selectedPath.path)
        }
        let repoURL = URL(fileURLWithPath: topLevelPath, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()

        if relayWorktreeRoots.contains(where: { Self.isDescendant(repoURL, of: $0) }) {
            throw ValidationError.relayWorkerWorktree(repoURL.path)
        }

        let commonDirectory = try gitDirectory(
            arguments: ["rev-parse", "--path-format=absolute", "--git-common-dir"],
            fallbackArguments: ["rev-parse", "--git-common-dir"],
            repoURL: repoURL
        )
        let gitDirectory = try gitDirectory(
            arguments: ["rev-parse", "--path-format=absolute", "--git-dir"],
            fallbackArguments: ["rev-parse", "--git-dir"],
            repoURL: repoURL
        )
        let commonFingerprint = Self.fingerprint(for: commonDirectory)
        let resourceIdentifier = Self.fileResourceIdentifier(for: repoURL)
        let committedProjectID = committedProjectIDReader?(repoURL)
            ?? readCommittedProjectID(repoURL: repoURL)

        var duplicates: [ProjectRegistrationDuplicate] = []
        for project in existingProjects {
            let existingSelected = URL(fileURLWithPath: project.selectedPath).standardizedFileURL
            let existingResolved = URL(fileURLWithPath: project.lastResolvedPath)
                .standardizedFileURL
                .resolvingSymlinksInPath()
            if existingSelected.path == selectedPath.path || existingResolved.path == repoURL.path {
                duplicates.append(.exactPath(existingProjectID: project.projectID))
            } else if let resourceIdentifier,
                      resourceIdentifier == project.fileResourceIdentifier {
                duplicates.append(.fileResource(existingProjectID: project.projectID))
            }
            if commonFingerprint == project.gitCommonDirectoryFingerprint {
                duplicates.append(.gitCommonDirectory(existingProjectID: project.projectID))
            }
            if let committedProjectID, committedProjectID == project.projectID {
                duplicates.append(.projectID(existingProjectID: project.projectID))
            }
        }

        return ProjectRegistrationCandidate(
            selectedPath: selectedPath,
            repoPath: repoURL,
            fileResourceIdentifier: resourceIdentifier,
            gitCommonDirectoryFingerprint: commonFingerprint,
            committedProjectID: committedProjectID,
            isUserWorktree: commonDirectory.path != gitDirectory.path,
            duplicates: duplicates
        )
    }

    static func defaultRelayWorktreeRoots(
        appSupportRoot: URL = ProjectRegistryV2Store.defaultAppSupportRoot()
    ) -> [URL] {
        [
            appSupportRoot.appendingPathComponent("workspaces", isDirectory: true),
            appSupportRoot
                .appendingPathComponent("orchestrator", isDirectory: true)
                .appendingPathComponent("workspaces", isDirectory: true),
        ]
    }

    static func fingerprint(for url: URL) -> String {
        let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath()
        let resourceID = fileResourceIdentifier(for: canonicalURL) ?? canonicalURL.path
        return "git-common-v1:\(stableDigest(resourceID))"
    }

    static func stableDigest(_ value: String) -> String {
        func fnv1a(seed: UInt64) -> UInt64 {
            var hash = seed
            for byte in value.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 1_099_511_628_211
            }
            return hash
        }
        return String(format: "%016llx%016llx", fnv1a(seed: 14_695_981_039_346_656_037), fnv1a(seed: 7_803_984_711_994_572_071))
    }

    private func gitDirectory(
        arguments: [String],
        fallbackArguments: [String],
        repoURL: URL
    ) throws -> URL {
        var result = try runGit(arguments, in: repoURL)
        if result.status != 0 {
            result = try runGit(fallbackArguments, in: repoURL)
        }
        guard result.status == 0 else {
            throw ValidationError.notGitRepository(repoURL.path)
        }
        let path = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let url: URL
        if path.hasPrefix("/") {
            url = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            url = repoURL.appendingPathComponent(path, isDirectory: true)
        }
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func readCommittedProjectID(repoURL: URL) -> String? {
        let candidates = [
            ".orchestrator/config.toml",
            ".orchestrator/project.toml",
        ]
        for path in candidates {
            guard let result = try? runGit(
                ["show", "refs/heads/relay/artifacts:\(path)"],
                in: repoURL
            ), result.status == 0 else {
                continue
            }
            for line in result.stdout.split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1).map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard parts.count == 2, parts[0] == "project_id" else { continue }
                let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    private func runGit(
        _ arguments: [String],
        in directory: URL
    ) throws -> (status: Int32, stdout: String) {
        let process = Process()
        // RR-569: the resolved Git, never Apple's launcher; nothing starts without one.
        process.executableURL = try RelayGit.executableURL()
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        )
    }

    private static func fileResourceIdentifier(for url: URL) -> String? {
        guard let identifier = try? url.resourceValues(
            forKeys: [.fileResourceIdentifierKey]
        ).fileResourceIdentifier else {
            return nil
        }
        return String(describing: identifier)
    }

    private static func isDescendant(_ candidate: URL, of root: URL) -> Bool {
        let candidatePath = candidate.standardizedFileURL.resolvingSymlinksInPath().path
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return candidatePath == rootPath || candidatePath.hasPrefix(prefix)
    }
}

final class ProjectRegistryV2Service {
    enum ServiceError: Error, CustomStringConvertible, Equatable {
        case duplicate(ProjectRegistrationDuplicate)
        case invalidBookmarkReference(ProjectBookmarkReference)
        case invalidProjectID(String)
        case projectNotFound(String)
        case identityMismatch(expected: String, found: String?)
        case confirmationRequired
        case projectUnavailable(String, RegisteredProjectAvailability)
        case appHomeTarget(String)
        case ambiguousProjectReference(String)
        case staleScope(String)
        case createTargetExists(String)
        case createFailed(String)
        case initializeExistingFailed(String)

        var description: String {
            switch self {
            case .duplicate(let duplicate):
                return "project registration duplicates \(duplicate.existingProjectID)"
            case .invalidBookmarkReference(let reference):
                return "project access grant used an invalid bookmark reference: \(reference.account)"
            case .invalidProjectID(let projectID):
                return "invalid project ID: \(projectID)"
            case .projectNotFound(let projectID):
                return "registered project not found: \(projectID)"
            case .identityMismatch(let expected, let found):
                return "project identity mismatch; expected \(expected), found \(found ?? "none")"
            case .confirmationRequired:
                return "removing a project requires explicit confirmation"
            case .projectUnavailable(let projectID, let availability):
                return "registered project \(projectID) is unavailable: \(availability.rawValue)"
            case .appHomeTarget(let path):
                return "Relay Runner application support cannot be used as a project: \(path)"
            case .ambiguousProjectReference(let reference):
                return "project reference is ambiguous: \(reference)"
            case .staleScope(let projectID):
                return "confirmed project scope is stale: \(projectID)"
            case .createTargetExists(let path):
                return "new project target already exists: \(path)"
            case .createFailed(let message):
                return "could not create project: \(message)"
            case .initializeExistingFailed(let message):
                return "could not initialize the selected folder as a Git repository: \(message)"
            }
        }
    }

    private let store: ProjectRegistryV2Store
    private let validator: ProjectRegistrationValidator
    private let accessGrants: ProjectAccessGrantManaging
    private let appSupportRoot: URL
    private let now: () -> Date
    private let makeProjectID: () -> String
    private let fileManager: FileManager
    private let gitRunner: ([String], URL) throws -> (status: Int32, stderr: String)

    init(
        store: ProjectRegistryV2Store,
        validator: ProjectRegistrationValidator,
        accessGrants: ProjectAccessGrantManaging,
        appSupportRoot: URL,
        fileManager: FileManager = .default,
        now: @escaping () -> Date = Date.init,
        makeProjectID: @escaping () -> String = { UUID().uuidString.lowercased() },
        gitRunner: (([String], URL) throws -> (status: Int32, stderr: String))? = nil
    ) {
        self.store = store
        self.validator = validator
        self.accessGrants = accessGrants
        self.appSupportRoot = appSupportRoot
        self.fileManager = fileManager
        self.now = now
        self.makeProjectID = makeProjectID
        self.gitRunner = gitRunner ?? Self.runGit
    }

    static func makeIfEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        appSupportRoot: URL = ProjectRegistryV2Store.defaultAppSupportRoot()
    ) -> ProjectRegistryV2Service? {
        guard ProjectRegistryV2Rollout.isEnabled(environment: environment) else { return nil }
        return ProjectRegistryV2Service(
            store: ProjectRegistryV2Store(appSupportRoot: appSupportRoot),
            validator: ProjectRegistrationValidator(
                relayWorktreeRoots: ProjectRegistrationValidator.defaultRelayWorktreeRoots(
                    appSupportRoot: appSupportRoot
                )
            ),
            accessGrants: ProjectAccessGrantManager(
                store: FileProjectBookmarkStore(appSupportRoot: appSupportRoot)
            ),
            appSupportRoot: appSupportRoot
        )
    }

    func load() throws -> ProjectRegistryV2Store.LoadResult {
        try store.load()
    }

    func projects() throws -> [RegisteredProjectV2] {
        try store.load().document.projects
    }

    var generalTasksDirectory: URL {
        appSupportRoot.appendingPathComponent("general-tasks", isDirectory: true)
            .standardizedFileURL
    }

    /// The built-in project uses the ordinary local project/worker machinery.
    /// Its initial commit is empty: existing user files and the index stay intact.
    @discardableResult
    func ensureGeneralTasksProject() throws -> RegisteredProjectV2 {
        let directory = generalTasksDirectory
        let expectedPath = appSupportRoot.standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent("general-tasks", isDirectory: true).path
        guard (try? fileManager.destinationOfSymbolicLink(atPath: directory.path)) == nil,
              directory.resolvingSymlinksInPath().path == expectedPath else {
            throw ServiceError.appHomeTarget(directory.path)
        }
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let gitDirectory = directory.appendingPathComponent(".git", isDirectory: true)
        guard (try? fileManager.destinationOfSymbolicLink(atPath: gitDirectory.path)) == nil else {
            throw ServiceError.createFailed("general-tasks must own its local Git directory")
        }
        let gitArguments = ["--git-dir=\(gitDirectory.path)", "--work-tree=\(directory.path)"]
        if fileManager.fileExists(atPath: gitDirectory.path) {
            let values = try gitDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw ServiceError.createFailed("general-tasks must own its local Git directory")
            }
        } else {
            let initialized = try gitRunner(gitArguments + [
                "-c", "core.hooksPath=/dev/null", "-c", "init.templateDir=",
                "init", "--initial-branch=main",
            ], directory)
            guard initialized.status == 0 else {
                throw ServiceError.createFailed(initialized.stderr)
            }
        }
        let head = try gitRunner(gitArguments + ["rev-parse", "--verify", "HEAD"], directory)
        if head.status != 0 {
            let committed = try gitRunner(gitArguments + [
                "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
                "-c", "user.name=Relay Runner", "-c", "user.email=relay-runner@localhost",
                "commit", "--allow-empty", "--only", "-m", "Initialize general tasks",
            ], directory)
            guard committed.status == 0 else {
                throw ServiceError.createFailed(committed.stderr)
            }
        }
        let candidate = try inspect(selectedURL: directory)
        guard candidate.repoPath.path == expectedPath else {
            throw ServiceError.appHomeTarget(candidate.repoPath.path)
        }
        if let duplicate = candidate.duplicates.first {
            var document = try store.load().document
            guard let index = document.projects.firstIndex(where: { $0.projectID == duplicate.existingProjectID }) else {
                throw ServiceError.projectNotFound(duplicate.existingProjectID)
            }
            let existing = document.projects[index]
            guard normalizedPath(existing.lastResolvedPath) == expectedPath,
                  existing.gitCommonDirectoryFingerprint == candidate.gitCommonDirectoryFingerprint else {
                throw ServiceError.identityMismatch(expected: existing.projectID, found: candidate.committedProjectID)
            }
            if existing.displayName == "general-tasks" {
                document.projects[index].displayName = "general"
                document.projects[index].updatedAt = now()
                try store.save(document)
            }
            return document.projects[index]
        }
        return try register(candidate: candidate, displayName: "general", selectAsActive: false)
    }

    func project(projectID: String) throws -> RegisteredProjectV2 {
        let document = try store.load().document
        guard let project = document.projects.first(where: { $0.projectID == projectID }) else {
            throw ServiceError.projectNotFound(projectID)
        }
        return project
    }

    func project(matching reference: String) throws -> RegisteredProjectV2 {
        let query = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = URL(fileURLWithPath: query).standardizedFileURL.resolvingSymlinksInPath().path
        let matches = try store.load().document.projects.filter { project in
            project.projectID.caseInsensitiveCompare(query) == .orderedSame
                || project.displayName.caseInsensitiveCompare(query) == .orderedSame
                || (query.caseInsensitiveCompare("general-tasks") == .orderedSame
                    && normalizedPath(project.lastResolvedPath) == normalizedPath(generalTasksDirectory.path))
                || normalizedPath(project.selectedPath) == path
                || normalizedPath(project.lastResolvedPath) == path
        }
        guard !matches.isEmpty else { throw ServiceError.projectNotFound(query) }
        guard matches.count == 1 else { throw ServiceError.ambiguousProjectReference(query) }
        return matches[0]
    }

    @discardableResult
    func confirmProject(
        projectID: String,
        issuedAt: Date? = nil
    ) throws -> ConfirmedProjectScopeToken {
        let refreshed = try refreshAvailability(projectID: projectID)
        guard refreshed.availability == .available else {
            throw ServiceError.projectUnavailable(projectID, refreshed.availability)
        }
        guard !isAppHomeTarget(refreshed.lastResolvedPath) else {
            throw ServiceError.appHomeTarget(refreshed.lastResolvedPath)
        }

        var document = try store.load().document
        guard let project = document.projects.first(where: { $0.projectID == projectID }) else {
            throw ServiceError.projectNotFound(projectID)
        }
        document.activeProjectID = projectID
        try store.save(document)
        return ConfirmedProjectScopeToken(
            project: project,
            registrySchemaVersion: document.schemaVersion,
            issuedAt: issuedAt ?? now()
        )
    }

    func confirmProject(
        matching reference: String,
        issuedAt: Date? = nil
    ) throws -> ConfirmedProjectScopeToken {
        let project = try project(matching: reference)
        return try confirmProject(projectID: project.projectID, issuedAt: issuedAt)
    }

    /// Issue a mutation token for an explicitly selected project without
    /// changing the registry's active-project preference.
    func scopeToken(
        matching reference: String,
        issuedAt: Date? = nil
    ) throws -> ConfirmedProjectScopeToken {
        let selected = try project(matching: reference)
        let refreshed = try refreshAvailability(projectID: selected.projectID)
        guard refreshed.availability == .available else {
            throw ServiceError.projectUnavailable(refreshed.projectID, refreshed.availability)
        }
        guard !isAppHomeTarget(refreshed.lastResolvedPath) else {
            throw ServiceError.appHomeTarget(refreshed.lastResolvedPath)
        }
        let document = try store.load().document
        guard let current = document.projects.first(where: { $0.projectID == refreshed.projectID }) else {
            throw ServiceError.projectNotFound(refreshed.projectID)
        }
        return ConfirmedProjectScopeToken(
            project: current,
            registrySchemaVersion: document.schemaVersion,
            issuedAt: issuedAt ?? now()
        )
    }

    /// RR-442: whether a record is the built-in general-tasks project.
    func isGeneralTasksProject(_ project: RegisteredProjectV2) -> Bool {
        normalizedPath(project.lastResolvedPath) == normalizedPath(generalTasksDirectory.path)
    }

    /// RR-442: one token per registered project that validates now, read from
    /// the registry as it stands. Availability is not refreshed here; the
    /// daemon still validates each token against the same records per call.
    func registeredScopeTokens(issuedAt: Date? = nil) throws -> [ConfirmedProjectScopeToken] {
        let document = try store.load().document
        let issued = issuedAt ?? now()
        return document.projects
            .map { ConfirmedProjectScopeToken(project: $0, registrySchemaVersion: document.schemaVersion, issuedAt: issued) }
            .filter { validateScopeToken($0).isValid }
    }

    func clearConfirmedProject() throws {
        var document = try store.load().document
        guard document.activeProjectID != nil else { return }
        document.activeProjectID = nil
        try store.save(document)
    }

    func validateScopeToken(_ token: ConfirmedProjectScopeToken) -> ProjectScopeValidation {
        guard token.version == ConfirmedProjectScopeToken.currentVersion else {
            return .invalidVersion
        }
        guard let document = try? store.load().document,
              document.schemaVersion == token.registrySchemaVersion else {
            return .staleRegistry
        }
        guard let project = document.projects.first(where: { $0.projectID == token.projectID }) else {
            return .missingProject
        }
        guard project.availability == .available else {
            return .unavailable(project.availability)
        }
        guard !isAppHomeTarget(project.lastResolvedPath) else {
            return .appHomeTarget
        }
        guard project.lastResolvedPath == token.repositoryPath,
              project.gitCommonDirectoryFingerprint == token.gitCommonDirectoryFingerprint else {
            return .identityMismatch
        }
        guard project.updatedAt == token.registryRecordUpdatedAt else {
            return .staleRegistry
        }
        return .valid(project)
    }

    func inspect(selectedURL: URL) throws -> ProjectRegistrationCandidate {
        let document = try store.load().document
        return try validator.validate(selectedURL: selectedURL, existingProjects: document.projects)
    }

    /// Registers a folder selected through Add Existing. Only this explicit UI
    /// path may initialize a non-Git directory; all other callers use inspect.
    @discardableResult
    func registerExistingProject(at selectedURL: URL) throws -> RegisteredProjectV2 {
        let selected = selectedURL.standardizedFileURL
        guard !isAppHomeTarget(selected.path) else {
            throw ServiceError.appHomeTarget(selected.path)
        }

        let candidate: ProjectRegistrationCandidate
        do {
            candidate = try inspect(selectedURL: selected)
        } catch ProjectRegistrationValidator.ValidationError.notGitRepository {
            do {
                let result = try gitRunner(["init", "--initial-branch=main"], selected)
                guard result.status == 0 else {
                    throw ServiceError.initializeExistingFailed(result.stderr)
                }
            } catch let error as ServiceError {
                throw error
            } catch {
                throw ServiceError.initializeExistingFailed(error.localizedDescription)
            }
            candidate = try inspect(selectedURL: selected)
        }
        return try register(candidate: candidate, displayName: candidate.repoPath.lastPathComponent)
    }

    /// Creates a new, otherwise empty Git repository and immediately registers
    /// it. A failed registration removes only the directory created by this
    /// operation; existing files and repositories are never adopted or removed.
    @discardableResult
    func createProject(
        at targetURL: URL,
        displayName: String? = nil
    ) throws -> RegisteredProjectV2 {
        let target = targetURL.standardizedFileURL
        guard !fileManager.fileExists(atPath: target.path) else {
            throw ServiceError.createTargetExists(target.path)
        }
        guard !isAppHomeTarget(target.path) else {
            throw ServiceError.appHomeTarget(target.path)
        }

        var createdDirectory = false
        do {
            try fileManager.createDirectory(at: target, withIntermediateDirectories: false)
            createdDirectory = true
            let result = try gitRunner(["init", "--initial-branch=main"], target)
            guard result.status == 0 else {
                throw ServiceError.createFailed(result.stderr)
            }
            let candidate = try inspect(selectedURL: target)
            return try register(
                candidate: candidate,
                displayName: displayName ?? target.lastPathComponent
            )
        } catch {
            if createdDirectory {
                try? fileManager.removeItem(at: target)
            }
            throw error
        }
    }

    @discardableResult
    func register(
        candidate: ProjectRegistrationCandidate,
        displayName: String,
        remote: ProjectRemoteMetadata = .localOnly,
        selectAsActive: Bool = true
    ) throws -> RegisteredProjectV2 {
        var document = try store.load().document
        let candidate = try validator.validate(
            selectedURL: candidate.selectedPath,
            existingProjects: document.projects
        )
        if let duplicate = candidate.duplicates.first {
            throw ServiceError.duplicate(duplicate)
        }
        let projectID = candidate.committedProjectID ?? makeProjectID()
        guard ProjectRegistryV2Identity.isValid(projectID) else {
            throw ServiceError.invalidProjectID(projectID)
        }

        if document.projects.contains(where: { $0.projectID == projectID }) {
            throw ServiceError.duplicate(.projectID(existingProjectID: projectID))
        }

        let timestamp = now()
        let reference = try accessGrants.storeGrant(
            for: candidate.selectedPath,
            projectID: projectID
        )
        let normalizedDisplayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = RegisteredProjectV2(
            projectID: projectID,
            displayName: normalizedDisplayName.isEmpty
                ? candidate.repoPath.lastPathComponent
                : normalizedDisplayName,
            selectedPath: candidate.selectedPath.path,
            lastResolvedPath: candidate.repoPath.path,
            fileResourceIdentifier: candidate.fileResourceIdentifier,
            gitCommonDirectoryFingerprint: candidate.gitCommonDirectoryFingerprint,
            worktreeKind: candidate.isUserWorktree ? .userManaged : .primary,
            remote: remote,
            availability: .available,
            bookmarkReference: reference,
            createdAt: timestamp,
            updatedAt: timestamp,
            lastResolvedAt: timestamp,
            legacyRecordID: nil
        )
        document.projects.append(record)
        document.projects.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        if selectAsActive {
            document.activeProjectID = projectID
        }
        do {
            try store.save(document)
        } catch {
            try? accessGrants.releaseGrant(reference: reference)
            throw error
        }
        return record
    }

    @discardableResult
    func locate(projectID: String, selectedURL: URL) throws -> RegisteredProjectV2 {
        var document = try store.load().document
        guard let index = document.projects.firstIndex(where: { $0.projectID == projectID }) else {
            throw ServiceError.projectNotFound(projectID)
        }
        let original = document.projects[index]
        let candidate = try validator.validate(selectedURL: selectedURL, existingProjects: document.projects)
        if let duplicate = candidate.duplicates.first(where: { $0.existingProjectID != projectID }) {
            throw ServiceError.duplicate(duplicate)
        }
        if let committedProjectID = candidate.committedProjectID,
           committedProjectID != projectID {
            throw ServiceError.identityMismatch(expected: projectID, found: committedProjectID)
        }
        if candidate.committedProjectID == nil,
           candidate.gitCommonDirectoryFingerprint != original.gitCommonDirectoryFingerprint {
            throw ServiceError.identityMismatch(expected: projectID, found: nil)
        }

        let reference = try accessGrants.storeGrant(for: candidate.selectedPath, projectID: projectID)
        guard reference == document.projects[index].bookmarkReference else {
            try? accessGrants.releaseGrant(reference: reference)
            throw ServiceError.invalidBookmarkReference(reference)
        }
        let timestamp = now()
        document.projects[index].selectedPath = candidate.selectedPath.path
        document.projects[index].lastResolvedPath = candidate.repoPath.path
        document.projects[index].fileResourceIdentifier = candidate.fileResourceIdentifier
        document.projects[index].gitCommonDirectoryFingerprint = candidate.gitCommonDirectoryFingerprint
        document.projects[index].worktreeKind = candidate.isUserWorktree ? .userManaged : .primary
        document.projects[index].availability = .available
        document.projects[index].updatedAt = timestamp
        document.projects[index].lastResolvedAt = timestamp
        try store.save(document)
        return document.projects[index]
    }

    @discardableResult
    func refreshAvailability(projectID: String) throws -> RegisteredProjectV2 {
        var document = try store.load().document
        guard let index = document.projects.firstIndex(where: { $0.projectID == projectID }) else {
            throw ServiceError.projectNotFound(projectID)
        }
        var project = document.projects[index]
        var resolution = accessGrants.resolveGrant(reference: project.bookmarkReference)
        if case .requiresRegrant(.missing, _) = resolution,
           let recoveredURL = try recoverMissingBookmark(
               for: project,
               existingProjects: document.projects
           ) {
            resolution = .available(recoveredURL)
        }
        let newAvailability: RegisteredProjectAvailability

        switch resolution {
        case .requiresRegrant:
            newAvailability = .accessRequiresRegrant
        case .available(let url):
            var isDirectory: ObjCBool = false
            if !fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
                newAvailability = Self.isVolumeAvailable(for: url, fileManager: fileManager)
                    ? .missing
                    : .offline
            } else if let candidate = try? validator.validate(
                selectedURL: url,
                existingProjects: document.projects
            ) {
                let committedIDMatches = candidate.committedProjectID == projectID
                let commonDirectoryMatches = candidate.gitCommonDirectoryFingerprint
                    == project.gitCommonDirectoryFingerprint
                if !committedIDMatches && !commonDirectoryMatches {
                    newAvailability = .identityMismatch
                } else {
                    newAvailability = .available
                    project.lastResolvedPath = candidate.repoPath.path
                    project.fileResourceIdentifier = candidate.fileResourceIdentifier
                    project.gitCommonDirectoryFingerprint = candidate.gitCommonDirectoryFingerprint
                    project.lastResolvedAt = now()
                }
            } else {
                newAvailability = .identityMismatch
            }
        }

        project.availability = newAvailability
        var scopeRecord = project
        // A successful observation refreshes diagnostics, not project authority.
        // Keep outstanding scopes valid unless identity, location or access changes.
        scopeRecord.lastResolvedAt = document.projects[index].lastResolvedAt
        if scopeRecord != document.projects[index] {
            project.updatedAt = now()
        }
        if project != document.projects[index] {
            document.projects[index] = project
            try store.save(document)
        }
        return project
    }

    @discardableResult
    func migrateLegacy(_ legacy: ProjectRegistryDocument) throws -> ProjectRegistryV2Document {
        var document = try store.load().document
        let original = document
        var activeProjectIDByLegacyID: [String: String] = [:]

        for legacyProject in legacy.projects.sorted(by: { $0.id < $1.id }) {
            if let existing = document.projects.first(where: { $0.legacyRecordID == legacyProject.id }) {
                activeProjectIDByLegacyID[legacyProject.id] = existing.projectID
                continue
            }

            let selectedURL = URL(fileURLWithPath: legacyProject.repoPath, isDirectory: true)
            let candidate = try? validator.validate(
                selectedURL: selectedURL,
                existingProjects: document.projects
            )
            let committedProjectID = candidate?.committedProjectID
            let projectID: String
            if let committedProjectID, ProjectRegistryV2Identity.isValid(committedProjectID) {
                projectID = committedProjectID
            } else {
                projectID = "legacy-\(ProjectRegistrationValidator.stableDigest(legacyProject.id))"
            }
            if let existing = document.projects.first(where: { $0.projectID == projectID }) {
                activeProjectIDByLegacyID[legacyProject.id] = existing.projectID
                continue
            }

            let timestamp = legacyProject.lastSeenAt
            let record = RegisteredProjectV2(
                projectID: projectID,
                displayName: legacyProject.displayName,
                selectedPath: legacyProject.repoPath,
                lastResolvedPath: candidate?.repoPath.path ?? legacyProject.repoPath,
                fileResourceIdentifier: candidate?.fileResourceIdentifier,
                gitCommonDirectoryFingerprint: candidate?.gitCommonDirectoryFingerprint
                    ?? "legacy-path-v1:\(ProjectRegistrationValidator.stableDigest(legacyProject.repoPath))",
                worktreeKind: candidate?.isUserWorktree == true ? .userManaged : .primary,
                remote: .localOnly,
                availability: candidate == nil ? .missing : .accessRequiresRegrant,
                bookmarkReference: .project(projectID),
                createdAt: timestamp,
                updatedAt: timestamp,
                lastResolvedAt: candidate == nil ? nil : timestamp,
                legacyRecordID: legacyProject.id
            )
            document.projects.append(record)
            activeProjectIDByLegacyID[legacyProject.id] = projectID
        }

        document.projects.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        if let legacyActiveID = legacy.activeProjectID {
            document.activeProjectID = activeProjectIDByLegacyID[legacyActiveID]
        }
        if document != original {
            try store.save(document)
        }
        return document
    }

    func removeProject(projectID: String, confirmed: Bool) throws {
        guard confirmed else { throw ServiceError.confirmationRequired }
        guard ProjectRegistryV2Identity.isValid(projectID) else {
            throw ServiceError.invalidProjectID(projectID)
        }
        var document = try store.load().document
        guard let project = document.projects.first(where: { $0.projectID == projectID }) else {
            throw ServiceError.projectNotFound(projectID)
        }
        document.projects.removeAll { $0.projectID == projectID }
        if document.activeProjectID == projectID {
            document.activeProjectID = nil
        }
        try store.save(document)
        try accessGrants.releaseGrant(reference: project.bookmarkReference)

        for directory in ["indexes", "caches"] {
            let target = appSupportRoot
                .appendingPathComponent(directory, isDirectory: true)
                .appendingPathComponent(projectID, isDirectory: true)
            if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            }
        }
    }

    private func recoverMissingBookmark(
        for project: RegisteredProjectV2,
        existingProjects: [RegisteredProjectV2]
    ) throws -> URL? {
        var inspectedPaths = Set<String>()
        for rawPath in [project.selectedPath, project.lastResolvedPath] {
            let selectedURL = URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL
            guard inspectedPaths.insert(selectedURL.path).inserted,
                  let candidate = try? validator.validate(
                      selectedURL: selectedURL,
                      existingProjects: existingProjects
                  ) else {
                continue
            }
            let committedIDMatches = candidate.committedProjectID == project.projectID
            let commonDirectoryMatches = candidate.gitCommonDirectoryFingerprint
                == project.gitCommonDirectoryFingerprint
            guard committedIDMatches || commonDirectoryMatches else { continue }

            let reference = try accessGrants.storeGrant(
                for: candidate.selectedPath,
                projectID: project.projectID
            )
            guard reference == project.bookmarkReference else {
                try? accessGrants.releaseGrant(reference: reference)
                throw ServiceError.invalidBookmarkReference(reference)
            }
            return candidate.selectedPath
        }
        return nil
    }

    private static func isVolumeAvailable(for url: URL, fileManager: FileManager) -> Bool {
        let components = url.standardizedFileURL.pathComponents
        if components.count >= 3, components[1] == "Volumes" {
            let volumeRoot = URL(fileURLWithPath: "/Volumes", isDirectory: true)
                .appendingPathComponent(components[2], isDirectory: true)
            return fileManager.fileExists(atPath: volumeRoot.path)
        }
        return fileManager.fileExists(atPath: "/")
    }

    private func normalizedPath(_ rawPath: String) -> String {
        URL(fileURLWithPath: rawPath).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func isAppHomeTarget(_ rawPath: String) -> Bool {
        let candidate = normalizedPath(rawPath)
        let root = appSupportRoot.standardizedFileURL.resolvingSymlinksInPath().path
        if candidate == URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent("general-tasks", isDirectory: true).path {
            return false
        }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return candidate == root || candidate.hasPrefix(prefix)
    }

    private static func runGit(
        _ arguments: [String],
        in directory: URL
    ) throws -> (status: Int32, stderr: String) {
        let process = Process()
        // RR-569: the resolved Git, never Apple's launcher; nothing starts without one.
        process.executableURL = try RelayGit.executableURL()
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardOutput = Pipe()
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(
                decoding: stderr.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}
