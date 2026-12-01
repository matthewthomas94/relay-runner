import XCTest
@testable import relay_runner

final class ProjectRegistryV2Tests: XCTestCase {
    func testBuiltInGeneralTasksCreatesPrivateLocalProjectWithUsableEmptyHead() throws {
        let root = try makeTempDirectory(named: "built-in-general-tasks")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = makeService(root: root, projectID: "general-tasks-id")

        let project = try fixture.service.ensureGeneralTasksProject()
        let directory = fixture.service.generalTasksDirectory

        XCTAssertEqual(directory, fixture.appSupportRoot.appendingPathComponent("general-tasks", isDirectory: true))
        XCTAssertEqual(project.displayName, "general")
        XCTAssertEqual(project.lastResolvedPath, directory.resolvingSymlinksInPath().path)
        XCTAssertEqual(project.remote, .localOnly)
        XCTAssertNil(try fixture.service.load().document.activeProjectID)
        XCTAssertEqual(try runGitOutput(["branch", "--show-current"], in: directory), "main\n")
        XCTAssertEqual(try runGitOutput(["rev-list", "--count", "HEAD"], in: directory), "1\n")
        XCTAssertEqual(try runGitOutput(["ls-tree", "-r", "HEAD"], in: directory), "")
        XCTAssertEqual(try runGitOutput(["remote", "-v"], in: directory), "")
        let permissions = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o700)
        let token = try fixture.service.scopeToken(matching: directory.path)
        XCTAssertTrue(fixture.service.validateScopeToken(token).isValid)
        XCTAssertEqual(token.projectID, project.projectID)
        try runGit(["worktree", "add", "--detach", root.appendingPathComponent("worker").path, "HEAD"], in: directory)
    }

    func testBuiltInGeneralTasksCommitsWithNoGitIdentityConfigured() throws {
        // RR-573: a base Mac has no Git identity and may forbid guessing one.
        let root = try makeTempDirectory(named: "built-in-no-identity")
        defer { try? FileManager.default.removeItem(at: root) }
        let gitconfig = root.appendingPathComponent("gitconfig")
        let contents = "[user]\n\tuseConfigOnly = true\n"
        try contents.write(to: gitconfig, atomically: true, encoding: .utf8)
        let overrides = ["GIT_CONFIG_GLOBAL": gitconfig.path, "GIT_CONFIG_NOSYSTEM": "1"]
        let cleared = ["GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL", "EMAIL"]
        let previous = (Array(overrides.keys) + cleared).map { ($0, ProcessInfo.processInfo.environment[$0]) }
        defer {
            for (key, value) in previous {
                if let value { setenv(key, value, 1) } else { unsetenv(key) }
            }
        }
        for (key, value) in overrides { setenv(key, value, 1) }
        for key in cleared { unsetenv(key) }
        let fixture = makeService(root: root, projectID: "general-tasks-id")

        _ = try fixture.service.ensureGeneralTasksProject()

        let relay = "Relay Runner <relay-runner@localhost>"
        XCTAssertEqual(
            try runGitOutput(["log", "-1", "--format=%an <%ae>|%cn <%ce>"], in: fixture.service.generalTasksDirectory),
            "\(relay)|\(relay)\n"
        )
        XCTAssertEqual(try String(contentsOf: gitconfig, encoding: .utf8), contents)
    }

    func testBuiltInGeneralTasksIsIdempotentAndPreservesOtherActiveProject() throws {
        let root = try makeTempDirectory(named: "built-in-preservation")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = makeService(root: root, projectID: "existing-project")
        let repository = root.appendingPathComponent("existing", isDirectory: true)
        try makeCommittedGitRepo(at: repository)
        let originalProject = try fixture.service.register(
            candidate: fixture.service.inspect(selectedURL: repository), displayName: "Existing"
        )
        let repositoryBefore = try repositorySnapshot(repository)
        let service = ProjectRegistryV2Service(
            store: fixture.store,
            validator: ProjectRegistrationValidator(relayWorktreeRoots: []),
            accessGrants: fixture.grants,
            appSupportRoot: fixture.appSupportRoot,
            makeProjectID: { "built-in-project" }
        )

        let first = try service.ensureGeneralTasksProject()
        var legacy = try service.load().document
        let builtInIndex = try XCTUnwrap(legacy.projects.firstIndex { $0.projectID == first.projectID })
        legacy.projects[builtInIndex].displayName = "general-tasks"
        try fixture.store.save(legacy)
        let migrated = try service.ensureGeneralTasksProject()
        XCTAssertEqual(migrated.displayName, "general")
        XCTAssertEqual(migrated.projectID, first.projectID)
        XCTAssertEqual(migrated.lastResolvedPath, first.lastResolvedPath)
        XCTAssertEqual(migrated.gitCommonDirectoryFingerprint, first.gitCommonDirectoryFingerprint)
        XCTAssertEqual(try service.project(matching: "general").projectID, first.projectID)
        XCTAssertEqual(try service.project(matching: "general-tasks").projectID, first.projectID)
        let persistedFirst = try service.project(projectID: first.projectID)
        let registryBefore = try Data(contentsOf: fixture.store.primaryURL)
        let headBefore = try runGitOutput(["rev-parse", "HEAD"], in: service.generalTasksDirectory)
        let second = try service.ensureGeneralTasksProject()

        XCTAssertEqual(persistedFirst, second)
        XCTAssertEqual(try Data(contentsOf: fixture.store.primaryURL), registryBefore)
        XCTAssertEqual(try runGitOutput(["rev-parse", "HEAD"], in: service.generalTasksDirectory), headBefore)
        XCTAssertEqual(try service.load().document.activeProjectID, originalProject.projectID)
        XCTAssertEqual(try service.project(projectID: originalProject.projectID), originalProject)
        XCTAssertEqual(try repositorySnapshot(repository), repositoryBefore)
        XCTAssertEqual(try service.projects().count, 2)
        XCTAssertEqual(fixture.grants.storeCount, 2)
    }

    func testBuiltInBootstrapDoesNotCommitExistingFilesIndexOrRunHooks() throws {
        let root = try makeTempDirectory(named: "built-in-existing-files")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = makeService(root: root, projectID: "general-existing-files")
        let directory = fixture.service.generalTasksDirectory
        try makeGitRepo(at: directory)
        let keep = directory.appendingPathComponent("keep.txt")
        try Data("private existing content\n".utf8).write(to: keep)
        try runGit(["add", "keep.txt"], in: directory)
        let stagedBefore = try runGitOutput(["ls-files", "--stage"], in: directory)
        let hooks = root.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        let hook = hooks.appendingPathComponent("pre-commit")
        try Data("#!/bin/sh\nexit 99\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
        try runGit(["config", "core.hooksPath", hooks.path], in: directory)
        try runGit(["config", "commit.gpgsign", "true"], in: directory)

        _ = try fixture.service.ensureGeneralTasksProject()

        XCTAssertEqual(try Data(contentsOf: keep), Data("private existing content\n".utf8))
        XCTAssertEqual(try runGitOutput(["ls-tree", "-r", "HEAD"], in: directory), "")
        XCTAssertEqual(try runGitOutput(["ls-files", "--stage"], in: directory), stagedBefore)
        XCTAssertEqual(try runGitOutput(["config", "core.hooksPath"], in: directory), hooks.path + "\n")
        XCTAssertEqual(try runGitOutput(["config", "commit.gpgsign"], in: directory), "true\n")
    }

    func testBuiltInProjectKeepsOtherOperationalFoldersBlocked() throws {
        let root = try makeTempDirectory(named: "built-in-app-home-guard")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = makeService(root: root, projectID: "operational")
        _ = try fixture.service.ensureGeneralTasksProject()
        for component in ["files", "projects", "orchestrator", "general-tasks/nested"] {
            let folder = fixture.appSupportRoot.appendingPathComponent(component, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            XCTAssertThrowsError(try fixture.service.registerExistingProject(at: folder)) {
                XCTAssertEqual($0 as? ProjectRegistryV2Service.ServiceError, .appHomeTarget(folder.path))
            }
        }
        XCTAssertTrue(fixture.service.validateScopeToken(
            try fixture.service.scopeToken(matching: fixture.service.generalTasksDirectory.path)
        ).isValid)
    }

    func testBuiltInBootstrapRejectsSymlinkWithoutTouchingDestination() throws {
        let root = try makeTempDirectory(named: "built-in-symlink")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = makeService(root: root, projectID: "symlink-built-in")
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try makeCommittedGitRepo(at: outside)
        try FileManager.default.createDirectory(at: fixture.appSupportRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.service.generalTasksDirectory, withDestinationURL: outside)
        let before = try repositorySnapshot(outside)

        XCTAssertThrowsError(try fixture.service.ensureGeneralTasksProject())

        XCTAssertEqual(try repositorySnapshot(outside), before)
        XCTAssertTrue(try fixture.service.projects().isEmpty)
        XCTAssertEqual(fixture.grants.storeCount, 0)
    }

    func testBuiltInBootstrapFailureDoesNotRegisterOrSelectProject() throws {
        let root = try makeTempDirectory(named: "built-in-bootstrap-failure")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeStore(root: root)
        let grants = FakeAccessGrantManager()
        let service = ProjectRegistryV2Service(
            store: store,
            validator: ProjectRegistrationValidator(relayWorktreeRoots: []),
            accessGrants: grants,
            appSupportRoot: root.appendingPathComponent("app-support"),
            gitRunner: { _, _ in (status: 1, stderr: "bootstrap rejected") }
        )

        XCTAssertThrowsError(try service.ensureGeneralTasksProject())

        XCTAssertTrue(try service.projects().isEmpty)
        XCTAssertNil(try service.load().document.activeProjectID)
        XCTAssertEqual(grants.storeCount, 0)
    }

    func testAddExistingInitializesSelectedNonGitFolderAndRegistersIt() throws {
        let root = try makeTempDirectory(named: "add-existing")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("keep\n".utf8).write(to: folder.appendingPathComponent("keep.txt"))
        let fixture = makeService(root: root, projectID: "project-add-existing")

        XCTAssertThrowsError(try fixture.service.inspect(selectedURL: folder)) {
            XCTAssertEqual(
                $0 as? ProjectRegistrationValidator.ValidationError,
                .notGitRepository(folder.path)
            )
        }

        let project = try fixture.service.registerExistingProject(at: folder)

        XCTAssertEqual(project.projectID, "project-add-existing")
        XCTAssertEqual(project.selectedPath, folder.path)
        XCTAssertEqual(project.lastResolvedPath, folder.path)
        XCTAssertEqual(try runGitOutput(["branch", "--show-current"], in: folder), "main\n")
        XCTAssertEqual(try runGitOutput(["status", "--porcelain=v1"], in: folder), "?? keep.txt\n")
        XCTAssertEqual(try runGitOutput(["rev-list", "--count", "HEAD"], in: folder, allowedStatuses: [128]), "")
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("keep.txt")), Data("keep\n".utf8))
        XCTAssertEqual(try fixture.service.load().document.activeProjectID, project.projectID)
        XCTAssertEqual(fixture.grants.storeCount, 1)
    }

    func testAddExistingDoesNotReinitializeExistingRepositoryOrNestedSelection() throws {
        let root = try makeTempDirectory(named: "add-existing-repository")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appendingPathComponent("repository", isDirectory: true)
        let nested = repository.appendingPathComponent("nested", isDirectory: true)
        try makeCommittedGitRepo(at: repository)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let before = try repositorySnapshot(repository)
        let fixture = makeService(root: root, projectID: "project-existing")

        let project = try fixture.service.registerExistingProject(at: nested)

        XCTAssertEqual(project.selectedPath, nested.path)
        XCTAssertEqual(project.lastResolvedPath, repository.path)
        XCTAssertEqual(try repositorySnapshot(repository), before)
    }

    func testAddExistingInitializationFailureDoesNotRegisterOrGrantAccess() throws {
        let root = try makeTempDirectory(named: "add-existing-failure")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("keep\n".utf8).write(to: folder.appendingPathComponent("keep.txt"))
        let store = makeStore(root: root)
        let grants = FakeAccessGrantManager()
        let service = ProjectRegistryV2Service(
            store: store,
            validator: ProjectRegistrationValidator(relayWorktreeRoots: []),
            accessGrants: grants,
            appSupportRoot: root.appendingPathComponent("app-support"),
            makeProjectID: { "project-failure" },
            gitRunner: { _, _ in (status: 1, stderr: "permission denied") }
        )

        XCTAssertThrowsError(try service.registerExistingProject(at: folder)) {
            XCTAssertEqual(
                $0 as? ProjectRegistryV2Service.ServiceError,
                .initializeExistingFailed("permission denied")
            )
        }
        XCTAssertTrue(try service.load().document.projects.isEmpty)
        XCTAssertNil(try service.load().document.activeProjectID)
        XCTAssertEqual(grants.storeCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("keep.txt")), Data("keep\n".utf8))
    }

    func testRegistrationPersistsVersionedMetadataAndBookmarkReferenceWithoutBookmarkBytes() throws {
        let root = try makeTempDirectory(named: "registration")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("source", isDirectory: true)
        let symlink = root.appendingPathComponent("selected", isDirectory: true)
        try makeGitRepo(at: repo)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: repo)
        let before = try repositorySnapshot(repo)
        let fixture = makeService(root: root, projectID: "project-001")

        let candidate = try fixture.service.inspect(selectedURL: symlink)
        let project = try fixture.service.register(
            candidate: candidate,
            displayName: "Source",
            remote: ProjectRemoteMetadata(
                mode: .enabled,
                remoteName: "origin",
                artifactRef: "refs/heads/relay/artifacts"
            )
        )

        XCTAssertEqual(project.projectID, "project-001")
        XCTAssertEqual(project.selectedPath, symlink.standardizedFileURL.path)
        XCTAssertEqual(project.lastResolvedPath, repo.resolvingSymlinksInPath().path)
        XCTAssertFalse(project.gitCommonDirectoryFingerprint.isEmpty)
        XCTAssertEqual(project.availability, .available)
        XCTAssertEqual(project.bookmarkReference, .project("project-001"))
        XCTAssertEqual(fixture.grants.storedURLs["project-001"], symlink.standardizedFileURL)

        let load = try fixture.service.load()
        XCTAssertEqual(load.document.schemaVersion, 2)
        XCTAssertEqual(load.document.activeProjectID, "project-001")
        let json = try String(contentsOf: fixture.store.primaryURL, encoding: .utf8)
        XCTAssertTrue(json.contains("\"schema_version\" : 2"))
        XCTAssertTrue(json.contains(ProjectBookmarkReference.service))
        XCTAssertTrue(json.contains("\"account\" : \"project-001\""))
        XCTAssertFalse(json.contains("bookmark_data"))
        XCTAssertFalse(json.contains("security_scoped_bookmark"))
        XCTAssertEqual(try repositorySnapshot(repo), before)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: repo.appendingPathComponent(".orchestrator").path
        ))
    }

    func testFileBookmarkStorePersistsUnderApplicationSupportAndRemovesData() throws {
        let root = try makeTempDirectory(named: "file-bookmark-store")
        defer { try? FileManager.default.removeItem(at: root) }
        let appSupportRoot = root.appendingPathComponent("app-support", isDirectory: true)
        let store = FileProjectBookmarkStore(appSupportRoot: appSupportRoot)
        let reference = ProjectBookmarkReference.project("project-file-store")
        let data = Data("bookmark-data".utf8)
        let bookmarkURL = appSupportRoot
            .appendingPathComponent("projects/bookmarks", isDirectory: true)
            .appendingPathComponent("project-file-store.bookmark")

        XCTAssertNil(try store.load(reference: reference))
        try store.store(data, reference: reference)

        XCTAssertEqual(try store.load(reference: reference), data)
        XCTAssertEqual(try Data(contentsOf: bookmarkURL), data)

        try store.remove(reference: reference)

        XCTAssertNil(try store.load(reference: reference))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bookmarkURL.path))
    }

    func testDefaultServiceStoresAndRemovesRegularBookmarkFile() throws {
        let root = try makeTempDirectory(named: "default-file-bookmark")
        defer { try? FileManager.default.removeItem(at: root) }
        let appSupportRoot = root.appendingPathComponent("app-support", isDirectory: true)
        let repo = root.appendingPathComponent("source", isDirectory: true)
        try makeGitRepo(at: repo)
        let service = try XCTUnwrap(ProjectRegistryV2Service.makeIfEnabled(
            appSupportRoot: appSupportRoot
        ))

        let project = try service.register(
            candidate: service.inspect(selectedURL: repo),
            displayName: "Source"
        )
        let bookmarkURL = appSupportRoot
            .appendingPathComponent("projects/bookmarks", isDirectory: true)
            .appendingPathComponent("\(project.projectID).bookmark")

        XCTAssertTrue(FileManager.default.fileExists(atPath: bookmarkURL.path))
        XCTAssertFalse(try Data(contentsOf: bookmarkURL).isEmpty)
        XCTAssertEqual(
            try service.refreshAvailability(projectID: project.projectID).availability,
            .available
        )

        try service.removeProject(projectID: project.projectID, confirmed: true)

        XCTAssertFalse(FileManager.default.fileExists(atPath: bookmarkURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.path))
    }

    func testAtomicStoreRecoversCorruptPrimaryFromLastKnownGoodBackup() throws {
        let root = try makeTempDirectory(named: "recovery")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeStore(root: root)
        let first = document(projectID: "first")
        let second = document(projectID: "second")
        try store.save(first)
        try store.save(second)
        try Data("not-json".utf8).write(to: store.primaryURL)

        let result = try store.load()

        XCTAssertEqual(result.source, .recoveredFromBackup)
        XCTAssertEqual(result.document, first)
        XCTAssertEqual(result.quarantinedFiles.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.quarantinedFiles[0].path))
        XCTAssertEqual(try store.load().document, first)
        XCTAssertEqual(
            try JSONDecoder.registryV2.decode(
                ProjectRegistryV2Document.self,
                from: Data(contentsOf: store.backupURL)
            ),
            first
        )
    }

    func testStoreQuarantinesUnusableCopiesAndTreatsTotalLossAsValidEmptyRegistry() throws {
        let root = try makeTempDirectory(named: "quarantine")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeStore(root: root)
        try FileManager.default.createDirectory(
            at: store.primaryURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("broken-primary".utf8).write(to: store.primaryURL)
        try Data("broken-backup".utf8).write(to: store.backupURL)

        let quarantined = try store.load()

        XCTAssertEqual(quarantined.source, .emptyAfterQuarantine)
        XCTAssertEqual(quarantined.document, .empty)
        XCTAssertEqual(quarantined.quarantinedFiles.count, 2)
        XCTAssertTrue(quarantined.quarantinedFiles.allSatisfy {
            FileManager.default.fileExists(atPath: $0.path)
        })
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.backupURL.path))
        XCTAssertEqual(try store.load().source, .primary)
        XCTAssertEqual(try store.load().document, .empty)

        let lostRoot = try makeTempDirectory(named: "total-loss")
        defer { try? FileManager.default.removeItem(at: lostRoot) }
        let totalLoss = try makeStore(root: lostRoot).load()
        XCTAssertEqual(totalLoss.source, .emptyAfterTotalLoss)
        XCTAssertEqual(totalLoss.document, .empty)
    }

    func testLegacyMigrationIsDeterministicIdempotentAndDoesNotMutateRepositories() throws {
        let root = try makeTempDirectory(named: "migration")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("legacy", isDirectory: true)
        try makeGitRepo(at: repo)
        try Data("keep\n".utf8).write(to: repo.appendingPathComponent("local.txt"))
        let before = try repositorySnapshot(repo)
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let legacyRecord = RegisteredProject(
            id: repo.path,
            repoPath: repo.path,
            alias: "legacy",
            displayName: "Legacy Project",
            lastSeenAt: timestamp,
            lastActivationSource: .programmatic,
            providers: [:]
        )
        let legacy = ProjectRegistryDocument(
            activeProjectID: repo.path,
            activeWorkspaceRootID: nil,
            workspaceRoots: [],
            projects: [legacyRecord]
        )
        let fixture = makeService(root: root, projectID: "unused")

        let first = try fixture.service.migrateLegacy(legacy)
        let firstData = try Data(contentsOf: fixture.store.primaryURL)
        let second = try fixture.service.migrateLegacy(legacy)

        XCTAssertEqual(second, first)
        XCTAssertEqual(try Data(contentsOf: fixture.store.primaryURL), firstData)
        let project = try XCTUnwrap(first.projects.first)
        XCTAssertTrue(project.projectID.hasPrefix("legacy-"))
        XCTAssertEqual(first.activeProjectID, project.projectID)
        XCTAssertEqual(project.legacyRecordID, repo.path)
        XCTAssertEqual(project.availability, .accessRequiresRegrant)
        XCTAssertEqual(project.bookmarkReference, .project(project.projectID))
        XCTAssertTrue(fixture.grants.storedURLs.isEmpty)
        XCTAssertEqual(try repositorySnapshot(repo), before)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: repo.appendingPathComponent(".orchestrator").path
        ))
    }

    func testValidationDistinguishesDuplicateLayersAndAcceptsUserWorktrees() throws {
        let root = try makeTempDirectory(named: "duplicates")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("primary", isDirectory: true)
        try makeCommittedGitRepo(at: repo)
        let baseValidator = ProjectRegistrationValidator(relayWorktreeRoots: [])
        let first = try baseValidator.validate(selectedURL: repo, existingProjects: [])
        let existing = record(projectID: "stable-project", candidate: first)

        let exact = try baseValidator.validate(selectedURL: repo, existingProjects: [existing])
        XCTAssertTrue(exact.duplicates.contains(.exactPath(existingProjectID: "stable-project")))
        XCTAssertTrue(exact.duplicates.contains(.gitCommonDirectory(existingProjectID: "stable-project")))

        var resourceOnly = existing
        resourceOnly.selectedPath = root.appendingPathComponent("old-selection").path
        resourceOnly.lastResolvedPath = root.appendingPathComponent("old-resolution").path
        resourceOnly.gitCommonDirectoryFingerprint = "different"
        let fileDuplicate = try baseValidator.validate(
            selectedURL: repo,
            existingProjects: [resourceOnly]
        )
        XCTAssertEqual(fileDuplicate.duplicates, [
            .fileResource(existingProjectID: "stable-project"),
        ])

        let secondRepo = root.appendingPathComponent("clone", isDirectory: true)
        try makeGitRepo(at: secondRepo)
        let identityValidator = ProjectRegistrationValidator(
            relayWorktreeRoots: [],
            committedProjectIDReader: { _ in "stable-project" }
        )
        let projectIDDuplicate = try identityValidator.validate(
            selectedURL: secondRepo,
            existingProjects: [existing]
        )
        XCTAssertTrue(projectIDDuplicate.duplicates.contains(
            .projectID(existingProjectID: "stable-project")
        ))

        let userWorktree = root.appendingPathComponent("user-worktree", isDirectory: true)
        try runGit(["worktree", "add", "-q", "-b", "user-worktree", userWorktree.path], in: repo)
        let worktreeCandidate = try baseValidator.validate(
            selectedURL: userWorktree,
            existingProjects: [existing]
        )
        XCTAssertTrue(worktreeCandidate.isUserWorktree)
        XCTAssertTrue(worktreeCandidate.duplicates.contains(
            .gitCommonDirectory(existingProjectID: "stable-project")
        ))
    }

    func testValidationRejectsBareRepositoriesAndRelayWorkerWorktrees() throws {
        let root = try makeTempDirectory(named: "rejections")
        defer { try? FileManager.default.removeItem(at: root) }
        let bare = root.appendingPathComponent("bare.git", isDirectory: true)
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        try runGit(["init", "--bare", "--quiet"], in: bare)
        let validator = ProjectRegistrationValidator(relayWorktreeRoots: [])

        XCTAssertThrowsError(try validator.validate(selectedURL: bare, existingProjects: [])) {
            XCTAssertEqual(
                $0 as? ProjectRegistrationValidator.ValidationError,
                .bareRepository(bare.path)
            )
        }

        let relayRoot = root.appendingPathComponent("app/workspaces", isDirectory: true)
        let relayRepo = relayRoot.appendingPathComponent("rr-281", isDirectory: true)
        try makeGitRepo(at: relayRepo)
        let relayValidator = ProjectRegistrationValidator(relayWorktreeRoots: [relayRoot])
        XCTAssertThrowsError(try relayValidator.validate(
            selectedURL: relayRepo,
            existingProjects: []
        )) {
            XCTAssertEqual(
                $0 as? ProjectRegistrationValidator.ValidationError,
                .relayWorkerWorktree(relayRepo.path)
            )
        }
    }

    func testAvailabilitySurfacesStaleMissingOfflineAndMovedStatesWithoutChangingIdentity() throws {
        let root = try makeTempDirectory(named: "availability")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("project", isDirectory: true)
        try makeGitRepo(at: repo)
        let fixture = makeService(root: root, projectID: "project-availability")
        let candidate = try fixture.service.inspect(selectedURL: repo)
        _ = try fixture.service.register(candidate: candidate, displayName: "Project")

        fixture.grants.resolutions["project-availability"] = .requiresRegrant(
            .stale,
            lastKnownURL: repo
        )
        XCTAssertEqual(
            try fixture.service.refreshAvailability(projectID: "project-availability").availability,
            .accessRequiresRegrant
        )
        XCTAssertEqual(fixture.grants.storeCount, 1, "stale grants must not refresh silently")

        let missing = root.appendingPathComponent("deleted-project", isDirectory: true)
        fixture.grants.resolutions["project-availability"] = .available(missing)
        XCTAssertEqual(
            try fixture.service.refreshAvailability(projectID: "project-availability").availability,
            .missing
        )

        let offline = URL(fileURLWithPath: "/Volumes/RelayRunnerMissing/project", isDirectory: true)
        fixture.grants.resolutions["project-availability"] = .available(offline)
        XCTAssertEqual(
            try fixture.service.refreshAvailability(projectID: "project-availability").availability,
            .offline
        )

        let moved = root.appendingPathComponent("renamed-project", isDirectory: true)
        try FileManager.default.moveItem(at: repo, to: moved)
        fixture.grants.resolutions["project-availability"] = .available(moved)
        let recovered = try fixture.service.refreshAvailability(projectID: "project-availability")
        XCTAssertEqual(recovered.availability, .available)
        XCTAssertEqual(recovered.projectID, "project-availability")
        XCTAssertEqual(recovered.lastResolvedPath, moved.path)
        XCTAssertEqual(recovered.selectedPath, repo.path)
    }

    func testMissingBookmarkRebuildsFromValidatedRegisteredPath() throws {
        let root = try makeTempDirectory(named: "missing-bookmark-migration")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("project", isDirectory: true)
        try makeGitRepo(at: repo)
        let fixture = makeService(root: root, projectID: "unused")
        let candidate = try fixture.service.inspect(selectedURL: repo)
        let project = record(projectID: "project-migration", candidate: candidate)
        try fixture.store.save(ProjectRegistryV2Document(
            schemaVersion: ProjectRegistryV2Document.currentSchemaVersion,
            activeProjectID: nil,
            projects: [project]
        ))

        XCTAssertEqual(fixture.grants.storeCount, 0)

        let migrated = try fixture.service.refreshAvailability(projectID: project.projectID)

        XCTAssertEqual(migrated.availability, .available)
        XCTAssertEqual(fixture.grants.storeCount, 1)
        XCTAssertEqual(
            fixture.grants.storedURLs[project.projectID],
            repo.standardizedFileURL
        )
    }

    func testMissingBookmarkDoesNotRebuildForDifferentRepositoryIdentity() throws {
        let root = try makeTempDirectory(named: "missing-bookmark-identity")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("project", isDirectory: true)
        try makeGitRepo(at: repo)
        let fixture = makeService(root: root, projectID: "unused")
        let candidate = try fixture.service.inspect(selectedURL: repo)
        var project = record(projectID: "project-mismatch", candidate: candidate)
        project.gitCommonDirectoryFingerprint = "different-repository"
        try fixture.store.save(ProjectRegistryV2Document(
            schemaVersion: ProjectRegistryV2Document.currentSchemaVersion,
            activeProjectID: nil,
            projects: [project]
        ))

        let unresolved = try fixture.service.refreshAvailability(projectID: project.projectID)

        XCTAssertEqual(unresolved.availability, .accessRequiresRegrant)
        XCTAssertEqual(fixture.grants.storeCount, 0)
    }

    func testLocateRequiresMatchingIdentityBeforeReplacingGrant() throws {
        let root = try makeTempDirectory(named: "locate")
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original", isDirectory: true)
        let replacement = root.appendingPathComponent("replacement", isDirectory: true)
        try makeGitRepo(at: original)
        try makeGitRepo(at: replacement)
        let store = makeStore(root: root)
        let grants = FakeAccessGrantManager()
        let validator = ProjectRegistrationValidator(
            relayWorktreeRoots: [],
            committedProjectIDReader: { url in
                url.lastPathComponent == "replacement" ? "different-project" : nil
            }
        )
        let service = ProjectRegistryV2Service(
            store: store,
            validator: validator,
            accessGrants: grants,
            appSupportRoot: root.appendingPathComponent("app-support"),
            makeProjectID: { "expected-project" }
        )
        _ = try service.register(
            candidate: service.inspect(selectedURL: original),
            displayName: "Expected"
        )

        XCTAssertThrowsError(try service.locate(
            projectID: "expected-project",
            selectedURL: replacement
        )) {
            XCTAssertEqual(
                $0 as? ProjectRegistryV2Service.ServiceError,
                .identityMismatch(expected: "expected-project", found: "different-project")
            )
        }
        XCTAssertEqual(grants.storeCount, 1)
        XCTAssertEqual(try service.load().document.projects.first?.lastResolvedPath, original.path)
    }

    func testRemoveClearsOnlyRelayOwnedStateAndReleasesAccessAfterConfirmation() throws {
        let root = try makeTempDirectory(named: "remove")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("project", isDirectory: true)
        try makeCommittedGitRepo(at: repo)
        let fixture = makeService(root: root, projectID: "project-remove")
        _ = try fixture.service.register(
            candidate: fixture.service.inspect(selectedURL: repo),
            displayName: "Project"
        )
        let cache = fixture.appSupportRoot.appendingPathComponent("caches/project-remove")
        let index = fixture.appSupportRoot.appendingPathComponent("indexes/project-remove")
        let unrelated = fixture.appSupportRoot.appendingPathComponent("keep.txt")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: unrelated)
        let before = try repositorySnapshot(repo)

        XCTAssertThrowsError(try fixture.service.removeProject(
            projectID: "project-remove",
            confirmed: false
        )) {
            XCTAssertEqual($0 as? ProjectRegistryV2Service.ServiceError, .confirmationRequired)
        }
        XCTAssertEqual(try fixture.service.load().document.projects.count, 1)

        try fixture.service.removeProject(projectID: "project-remove", confirmed: true)

        XCTAssertTrue(try fixture.service.load().document.projects.isEmpty)
        XCTAssertEqual(fixture.grants.released, [.project("project-remove")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        XCTAssertEqual(try repositorySnapshot(repo), before)
    }

    func testRolloutGateIsExplicitReversibleAndKeepsLegacyRegistrySeparate() throws {
        XCTAssertTrue(ProjectRegistryV2Rollout.isEnabled(environment: [:]))
        XCTAssertFalse(ProjectRegistryV2Rollout.isEnabled(environment: [
            ProjectRegistryV2Rollout.environmentKey: "0",
        ]))
        XCTAssertFalse(ProjectRegistryV2Rollout.isEnabled(environment: [
            ProjectRegistryV2Rollout.environmentKey: "unexpected",
        ]))
        XCTAssertTrue(ProjectRegistryV2Rollout.isEnabled(environment: [
            ProjectRegistryV2Rollout.environmentKey: "true",
        ]))

        let root = try makeTempDirectory(named: "gate")
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(ProjectRegistryV2Service.makeIfEnabled(
            environment: [ProjectRegistryV2Rollout.environmentKey: "0"],
            appSupportRoot: root
        ))
        XCTAssertNotNil(ProjectRegistryV2Service.makeIfEnabled(environment: [:], appSupportRoot: root))
        XCTAssertNotNil(ProjectRegistryV2Service.makeIfEnabled(
            environment: [ProjectRegistryV2Rollout.environmentKey: "1"],
            appSupportRoot: root
        ))
        XCTAssertEqual(
            ProjectRegistry(fileURL: root.appendingPathComponent("program/projects.json")).fileURL,
            root.appendingPathComponent("program/projects.json")
        )
        XCTAssertEqual(
            ProjectRegistryV2Store(appSupportRoot: root).primaryURL,
            root.appendingPathComponent("projects/registry-v2.json")
        )
    }

    func testRegistryV2WorkspaceOpensEmptyAndConfirmsOnlyAvailableProjects() throws {
        let root = try makeTempDirectory(named: "scope")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = makeService(root: root, projectID: "project-scope")

        let emptyScope = ProjectResolver.resolveWorkspaceScope(registryV2: fixture.service)
        if case .programBoard = emptyScope.route {
            XCTAssertTrue(emptyScope.projects.isEmpty)
        } else {
            XCTFail("An empty registry should still open the Workspace project surface.")
        }

        let repo = root.appendingPathComponent("source", isDirectory: true)
        try makeGitRepo(at: repo)
        let registered = try fixture.service.register(
            candidate: fixture.service.inspect(selectedURL: repo),
            displayName: "Scoped Project"
        )
        try fixture.service.clearConfirmedProject()

        let unconfirmed = ProjectResolver.resolveWorkspaceScope(registryV2: fixture.service)
        if case .programBoard = unconfirmed.route {
            XCTAssertEqual(unconfirmed.projects.map(\.projectID), [registered.projectID])
        } else {
            XCTFail("A registered but unconfirmed project should remain a Workspace choice.")
        }

        let actionToken = try fixture.service.scopeToken(matching: repo.path)
        XCTAssertEqual(actionToken.projectID, registered.projectID)
        XCTAssertNil(try fixture.service.load().document.activeProjectID)
        if case .valid = fixture.service.validateScopeToken(actionToken) {
            // A per-action scope is current without changing Workspace selection.
        } else {
            XCTFail("A per-action project token should validate.")
        }

        let token = try fixture.service.confirmProject(projectID: registered.projectID)
        XCTAssertEqual(token.projectID, registered.projectID)
        XCTAssertEqual(token.repositoryPath, repo.path)
        if case .valid(let project) = fixture.service.validateScopeToken(token) {
            XCTAssertEqual(project.projectID, registered.projectID)
        } else {
            XCTFail("A freshly confirmed project token should validate.")
        }
        if case .project(let project) = ProjectResolver.resolveWorkspaceScope(registryV2: fixture.service).route {
            XCTAssertEqual(project.projectID, registered.projectID)
        } else {
            XCTFail("A confirmed project should become the selected Workspace route.")
        }

        fixture.grants.resolutions[registered.projectID] = .requiresRegrant(.stale, lastKnownURL: repo)
        XCTAssertThrowsError(try fixture.service.confirmProject(projectID: registered.projectID))
        XCTAssertEqual(
            fixture.service.validateScopeToken(token),
            .unavailable(.accessRequiresRegrant)
        )
    }

    func testRegistryV2WorkspaceKeepsAllAvailableProjectsWhenOneIsActive() throws {
        let root = try makeTempDirectory(named: "multi-project-scope")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = makeService(root: root, projectID: "unused")
        let firstRepo = root.appendingPathComponent("first", isDirectory: true)
        let secondRepo = root.appendingPathComponent("second", isDirectory: true)
        try makeGitRepo(at: firstRepo)
        try makeGitRepo(at: secondRepo)

        let first = record(
            projectID: "project-first",
            candidate: try fixture.service.inspect(selectedURL: firstRepo)
        )
        let second = record(
            projectID: "project-second",
            candidate: try fixture.service.inspect(selectedURL: secondRepo)
        )
        try fixture.store.save(ProjectRegistryV2Document(
            schemaVersion: ProjectRegistryV2Document.currentSchemaVersion,
            activeProjectID: second.projectID,
            projects: [first, second]
        ))

        let scope = ProjectResolver.resolveWorkspaceScope(registryV2: fixture.service)

        XCTAssertEqual(scope.projects.map(\.projectID), [first.projectID, second.projectID])
        if case .project(let active) = scope.route {
            XCTAssertEqual(active.projectID, second.projectID)
        } else {
            XCTFail("The active project should remain the selected Workspace route.")
        }
    }

    func testMeetingNoteScopeRenewalUsesOriginalBindingAndRejectsChangedProject() throws {
        let root = try makeTempDirectory(named: "meeting-note-scope-renewal")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = makeService(root: root, projectID: "project-note")
        let repo = root.appendingPathComponent("source", isDirectory: true)
        try makeGitRepo(at: repo)
        let registered = try fixture.service.register(
            candidate: fixture.service.inspect(selectedURL: repo),
            displayName: "Meeting Note Project"
        )
        let binding = MeetingNoteProjectBinding(
            repositoryPath: registered.lastResolvedPath,
            expectedProjectID: registered.projectID,
            provider: "codex"
        )

        let encoded = try MeetingNoteProjectScopeResolver.renewedToken(
            for: binding,
            registry: fixture.service
        )
        let token = try XCTUnwrap(ConfirmedProjectScopeToken(encodedValue: encoded))
        XCTAssertEqual(token.projectID, registered.projectID)
        XCTAssertEqual(token.repositoryPath, binding.repositoryPath)
        XCTAssertTrue(fixture.service.validateScopeToken(token).isValid)

        let changedProject = MeetingNoteProjectBinding(
            repositoryPath: binding.repositoryPath,
            expectedProjectID: "another-project",
            provider: "claude"
        )
        XCTAssertThrowsError(try MeetingNoteProjectScopeResolver.renewedToken(
            for: changedProject,
            registry: fixture.service
        )) { error in
            XCTAssertEqual(error as? MeetingNoteCoordinatorError, .projectIdentityChanged)
        }

        fixture.grants.resolutions[registered.projectID] = .requiresRegrant(
            .stale,
            lastKnownURL: repo
        )
        XCTAssertThrowsError(try MeetingNoteProjectScopeResolver.renewedToken(
            for: binding,
            registry: fixture.service
        ))
    }

    func testScopeCoordinatorSeparatesSuggestionsInheritanceRedirectAndCancel() {
        let first = document(projectID: "first").projects[0]
        let second = document(projectID: "second").projects[0]
        let firstToken = ConfirmedProjectScopeToken(
            project: first,
            registrySchemaVersion: ProjectRegistryV2Document.currentSchemaVersion
        )
        let secondToken = ConfirmedProjectScopeToken(
            project: second,
            registrySchemaVersion: ProjectRegistryV2Document.currentSchemaVersion
        )
        let coordinator = ProjectScopeCoordinator()

        coordinator.suggest(projectID: first.projectID)
        XCTAssertNil(coordinator.inheritedToken())

        coordinator.confirm(firstToken)
        XCTAssertEqual(coordinator.inheritedToken(), firstToken)
        XCTAssertEqual(
            firstToken.encodedValue.flatMap(ConfirmedProjectScopeToken.init(encodedValue:)),
            firstToken
        )
        XCTAssertNil(coordinator.inheritedToken(for: second.projectID))

        coordinator.redirect(to: secondToken)
        XCTAssertEqual(coordinator.inheritedToken(), secondToken)
        coordinator.cancel(projectID: first.projectID)
        XCTAssertEqual(coordinator.inheritedToken(), secondToken)
        coordinator.cancel(projectID: second.projectID)
        XCTAssertNil(coordinator.inheritedToken())
    }

    func testRegistryV2RejectsApplicationSupportAsAConfirmedSessionTarget() throws {
        let root = try makeTempDirectory(named: "app-home-scope")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = makeService(root: root, projectID: "project-app-home")
        let repo = fixture.appSupportRoot.appendingPathComponent("nested-repo", isDirectory: true)
        try makeGitRepo(at: repo)
        let project = try fixture.service.register(
            candidate: fixture.service.inspect(selectedURL: repo),
            displayName: "Invalid App Home Project"
        )

        XCTAssertThrowsError(try fixture.service.confirmProject(projectID: project.projectID)) { error in
            XCTAssertEqual(
                error as? ProjectRegistryV2Service.ServiceError,
                .appHomeTarget(repo.path)
            )
        }
    }

    func testCreateProjectInitializesRegistersAndRollsBackRejectedTargets() throws {
        let root = try makeTempDirectory(named: "create-project")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = makeService(root: root, projectID: "project-created")
        let target = root.appendingPathComponent("Created", isDirectory: true)

        let project = try fixture.service.createProject(at: target)

        XCTAssertEqual(project.projectID, "project-created")
        XCTAssertEqual(project.displayName, "Created")
        XCTAssertEqual(project.availability, .available)
        XCTAssertTrue(
            try runGitOutput(["rev-parse", "--show-toplevel"], in: target)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .hasSuffix("/create-project/Created")
        )

        let existing = root.appendingPathComponent("existing", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: existing.appendingPathComponent("keep.txt"))
        XCTAssertThrowsError(try fixture.service.createProject(at: existing)) {
            XCTAssertEqual(
                $0 as? ProjectRegistryV2Service.ServiceError,
                .createTargetExists(existing.path)
            )
        }
        XCTAssertEqual(
            try String(contentsOf: existing.appendingPathComponent("keep.txt"), encoding: .utf8),
            "keep"
        )
    }

    func testAccessGrantManagerSurfacesStaleAndRevokedBookmarksWithoutSilentRefresh() throws {
        let store = MemoryBookmarkStore()
        let codec = FakeBookmarkCodec()
        let manager = ProjectAccessGrantManager(store: store, codec: codec)
        let reference = try manager.storeGrant(
            for: URL(fileURLWithPath: "/tmp/project"),
            projectID: "project-grant"
        )
        XCTAssertEqual(reference.serviceName, "com.relayrunner.project-bookmark")
        XCTAssertEqual(reference.account, "project-grant")
        XCTAssertEqual(store.storeCount, 1)

        codec.resolvedURL = URL(fileURLWithPath: "/tmp/moved-project")
        codec.isStale = true
        XCTAssertEqual(
            manager.resolveGrant(reference: reference),
            .requiresRegrant(.stale, lastKnownURL: codec.resolvedURL)
        )
        XCTAssertEqual(store.storeCount, 1)

        codec.error = TestError.expected
        XCTAssertEqual(
            manager.resolveGrant(reference: reference),
            .requiresRegrant(.revokedOrUnreadable, lastKnownURL: nil)
        )
    }

    func testAvailabilityObservationPreservesScopeUntilAccessChanges() throws {
        let root = try makeTempDirectory(named: "stable-observation-scope")
        defer { try? FileManager.default.removeItem(at: root) }
        var timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let fixture = makeService(root: root, projectID: "stable-scope", now: { timestamp })
        let repo = root.appendingPathComponent("source", isDirectory: true)
        try makeGitRepo(at: repo)
        let project = try fixture.service.register(
            candidate: fixture.service.inspect(selectedURL: repo), displayName: "Stable Scope"
        )
        let token = try fixture.service.scopeToken(matching: repo.path)

        timestamp.addTimeInterval(2)
        let observed = try fixture.service.refreshAvailability(projectID: project.projectID)
        XCTAssertEqual(observed.updatedAt, token.registryRecordUpdatedAt)
        XCTAssertEqual(observed.lastResolvedAt, timestamp)
        XCTAssertTrue(fixture.service.validateScopeToken(token).isValid)
        timestamp.addTimeInterval(2)
        _ = try fixture.service.scopeToken(matching: repo.path)
        XCTAssertTrue(fixture.service.validateScopeToken(token).isValid)

        fixture.grants.resolutions[project.projectID] = .requiresRegrant(.stale, lastKnownURL: repo)
        timestamp.addTimeInterval(2)
        let unavailable = try fixture.service.refreshAvailability(projectID: project.projectID)
        XCTAssertNotEqual(unavailable.updatedAt, token.registryRecordUpdatedAt)
        XCTAssertFalse(fixture.service.validateScopeToken(token).isValid)
    }

    private func makeService(
        root: URL,
        projectID: String,
        now: @escaping () -> Date = { Date(timeIntervalSince1970: 1_700_000_000) }
    ) -> (
        service: ProjectRegistryV2Service,
        store: ProjectRegistryV2Store,
        grants: FakeAccessGrantManager,
        appSupportRoot: URL
    ) {
        let appSupportRoot = root.appendingPathComponent("app-support", isDirectory: true)
        let store = makeStore(root: root)
        let grants = FakeAccessGrantManager()
        return (
            ProjectRegistryV2Service(
                store: store,
                validator: ProjectRegistrationValidator(relayWorktreeRoots: []),
                accessGrants: grants,
                appSupportRoot: appSupportRoot,
                now: now,
                makeProjectID: { projectID }
            ),
            store,
            grants,
            appSupportRoot
        )
    }

    private func makeStore(root: URL) -> ProjectRegistryV2Store {
        let state = root.appendingPathComponent("registry-state", isDirectory: true)
        return ProjectRegistryV2Store(
            primaryURL: state.appendingPathComponent("registry-v2.json"),
            backupURL: state.appendingPathComponent("registry-v2.backup.json"),
            quarantineDirectoryURL: state.appendingPathComponent("quarantine", isDirectory: true),
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
    }

    private func document(projectID: String) -> ProjectRegistryV2Document {
        ProjectRegistryV2Document(
            schemaVersion: 2,
            activeProjectID: projectID,
            projects: [RegisteredProjectV2(
                projectID: projectID,
                displayName: projectID,
                selectedPath: "/tmp/\(projectID)",
                lastResolvedPath: "/tmp/\(projectID)",
                fileResourceIdentifier: nil,
                gitCommonDirectoryFingerprint: "fingerprint-\(projectID)",
                worktreeKind: .primary,
                remote: .localOnly,
                availability: .available,
                bookmarkReference: .project(projectID),
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                lastResolvedAt: Date(timeIntervalSince1970: 1_700_000_000),
                legacyRecordID: nil
            )]
        )
    }

    private func record(
        projectID: String,
        candidate: ProjectRegistrationCandidate
    ) -> RegisteredProjectV2 {
        RegisteredProjectV2(
            projectID: projectID,
            displayName: projectID,
            selectedPath: candidate.selectedPath.path,
            lastResolvedPath: candidate.repoPath.path,
            fileResourceIdentifier: candidate.fileResourceIdentifier,
            gitCommonDirectoryFingerprint: candidate.gitCommonDirectoryFingerprint,
            worktreeKind: candidate.isUserWorktree ? .userManaged : .primary,
            remote: .localOnly,
            availability: .available,
            bookmarkReference: .project(projectID),
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastResolvedAt: Date(timeIntervalSince1970: 1_700_000_000),
            legacyRecordID: nil
        )
    }

    private struct RepositorySnapshot: Equatable {
        let status: String
        let refs: String
        let remotes: String
        let index: Data?
        let head: Data?
        let config: Data?
        let files: [String: Data]
    }

    private func repositorySnapshot(_ repo: URL) throws -> RepositorySnapshot {
        var files: [String: Data] = [:]
        if let enumerator = FileManager.default.enumerator(
            at: repo,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) {
            for case let url as URL in enumerator {
                let relative = String(url.path.dropFirst(repo.path.count + 1))
                if relative == ".git" {
                    enumerator.skipDescendants()
                    continue
                }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey])
                guard values.isRegularFile == true else { continue }
                files[relative] = try Data(contentsOf: url)
            }
        }
        return RepositorySnapshot(
            status: try runGitOutput(["status", "--porcelain=v1", "--untracked-files=all"], in: repo),
            refs: try runGitOutput(["show-ref"], in: repo, allowedStatuses: [0, 1]),
            remotes: try runGitOutput(["remote", "-v"], in: repo),
            index: try? Data(contentsOf: repo.appendingPathComponent(".git/index")),
            head: try? Data(contentsOf: repo.appendingPathComponent(".git/HEAD")),
            config: try? Data(contentsOf: repo.appendingPathComponent(".git/config")),
            files: files
        )
    }

    private func makeGitRepo(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try runGit(["init", "--quiet"], in: url)
    }

    private func makeCommittedGitRepo(at url: URL) throws {
        try makeGitRepo(at: url)
        try Data("fixture\n".utf8).write(to: url.appendingPathComponent("fixture.txt"))
        try runGit(["add", "fixture.txt"], in: url)
        try runGit([
            "-c", "user.name=Relay Runner Tests",
            "-c", "user.email=relay-runner-tests@example.invalid",
            "commit", "-q", "-m", "fixture",
        ], in: url)
    }

    private func makeTempDirectory(named name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProjectRegistryV2Tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func runGit(_ arguments: [String], in directory: URL) throws {
        _ = try runGitOutput(arguments, in: directory)
    }

    private func runGitOutput(
        _ arguments: [String],
        in directory: URL,
        allowedStatuses: Set<Int32> = [0]
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + arguments
        process.currentDirectoryURL = directory
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        XCTAssertTrue(allowedStatuses.contains(process.terminationStatus))
        return String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}

private final class FakeAccessGrantManager: ProjectAccessGrantManaging {
    var storedURLs: [String: URL] = [:]
    var resolutions: [String: ProjectAccessGrantResolution] = [:]
    var released: [ProjectBookmarkReference] = []
    var storeCount = 0

    func storeGrant(for url: URL, projectID: String) throws -> ProjectBookmarkReference {
        storeCount += 1
        storedURLs[projectID] = url
        resolutions[projectID] = .available(url)
        return .project(projectID)
    }

    func resolveGrant(reference: ProjectBookmarkReference) -> ProjectAccessGrantResolution {
        resolutions[reference.account] ?? .requiresRegrant(.missing, lastKnownURL: nil)
    }

    func releaseGrant(reference: ProjectBookmarkReference) throws {
        released.append(reference)
        storedURLs.removeValue(forKey: reference.account)
        resolutions.removeValue(forKey: reference.account)
    }
}

private final class MemoryBookmarkStore: ProjectBookmarkStoring {
    var values: [ProjectBookmarkReference: Data] = [:]
    var storeCount = 0

    func store(_ data: Data, reference: ProjectBookmarkReference) throws {
        storeCount += 1
        values[reference] = data
    }

    func load(reference: ProjectBookmarkReference) throws -> Data? {
        values[reference]
    }

    func remove(reference: ProjectBookmarkReference) throws {
        values.removeValue(forKey: reference)
    }
}

private final class FakeBookmarkCodec: ProjectBookmarkCoding {
    var resolvedURL = URL(fileURLWithPath: "/tmp/project")
    var isStale = false
    var error: Error?

    func makeBookmark(for url: URL) throws -> Data {
        Data(url.path.utf8)
    }

    func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        if let error { throw error }
        return (resolvedURL, isStale)
    }
}

private enum TestError: Error {
    case expected
}

private extension JSONDecoder {
    static var registryV2: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
