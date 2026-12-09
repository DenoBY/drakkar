import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Worktree trash", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorktreeTrashTests {
    /// A repository with one commit that ignores `.env`, and its workspace root next to it.
    private struct Fixture {
        let repo: TempRepository
        let layout: WorktreeLayout
        let manager: GitWorktreeManager

        var root: URL { repo.sibling("root") }
        var preferences: ProjectPreferences

        /// Where the teardown of ``withTeardown(_:)`` writes.
        var teardownMark: URL { repo.url.deletingLastPathComponent().appending(path: "teardown.txt") }

        init(trash: WorktreeTrash = WorktreeTrash()) async throws {
            repo = try await TempRepository()
            preferences = ProjectPreferences(root: repo.url)
            try repo.write(".gitignore", ".env\n")
            try repo.write("README.md", "readme\n")
            try await repo.commitAll("init")
            manager = GitWorktreeManager(
                git: TempRepository.client,
                workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
                runner: TempRepository.appRunner,
                shell: "/bin/sh",
                trash: trash
            )
            var settings = Settings()
            settings.worktreesFolder = repo.sibling("root").path(percentEncoded: false)
            layout = try await manager.layout(for: repo.url, settings: settings)
        }

        func create() async throws -> Workspace {
            try await manager.create(
                WorkspaceOptions(),
                in: repo.url,
                layout: layout,
                preferences: preferences,
                progress: nil
            ).workspace
        }

        func remove(
            _ steps: [RemovalStep],
            batch: UUID = UUID(),
            checkedTips: [String: String]? = nil
        ) async -> RemovalResult {
            await manager.remove(
                plan: steps,
                in: repo.url,
                preferences: preferences,
                trash: TrashRequest(root: root, batch: batch, branchTips: checkedTips),
                projects: nil
            )
        }

        /// Sets a teardown typed in Drakkar that writes its folder's name, the workspace's name and key, then
        /// exits with `status`.
        mutating func withTeardown(exiting status: Int = 0) {
            preferences.teardownCommand =
                #"printf '%s %s %s' "$(basename "$PWD")" "$DRAKKAR_WORKSPACE" "$DRAKKAR_WORKSPACE_KEY" > "#
                + "'\(teardownMark.path(percentEncoded: false))'; exit \(status)"
        }

        func teardownRan() -> String? {
            try? String(contentsOf: teardownMark, encoding: .utf8)
        }

        func listed() async throws -> [Worktree] {
            try await TempRepository.client.worktrees(in: repo.url)
        }

        func inventoryPaths() async throws -> [String] {
            let inventory = DiskWorktreeInventory(
                git: TempRepository.client,
                agents: AgentAdapters.registry,
                probes: [.claude: ClaudeCopyProbe.onThisMac(home: ClaudeFolders(root: repo.sibling("claude")))],
                home: repo.sibling("home"),
                creationDate: FileCreationDate.of,
                log: DrakkarLog.silent
            )
            return try await inventory.inventory(of: repo.url, legacyFolder: ".worktrees", drakkarRoot: root)
                .entries.map(\.worktree.path.lastPathComponent)
        }

        func branchExists(_ name: String) async throws -> Bool {
            try await TempRepository.client.branchExists(name, in: repo.url)
        }
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    @Test("Delete moves the folder to the trash; Undo brings it back with its ignored files and git is healthy")
    func trashAndUndo() async throws {
        let fixture = try await Fixture()
        let workspace = try await fixture.create()
        try fixture.repo.write(".env", "SECRET=1\n", in: workspace.path)
        let branch = try #require(workspace.branch)

        let result = await fixture.remove([
            .remove(workspace.path, force: .none), .deleteBranch(branch, force: false),
        ])
        #expect(result.completed)
        let record = try #require(result.trashed.first)
        #expect(!Self.exists(workspace.path))
        #expect(Self.exists(record.trashedFolder.appending(path: ".env")))
        #expect(record.trashFolder.contains("/root/.trash"))
        #expect(record.deleteBranch == .merged)
        #expect(try await fixture.inventoryPaths() == ["repo"])
        #expect(try await fixture.branchExists(branch))

        let failures = await fixture.manager.restore(result.trashed)
        #expect(failures.isEmpty)
        #expect(fixture.repo.read(".env", in: workspace.path) == "SECRET=1\n")
        #expect(!Self.exists(record.trashedFolder) && !Self.exists(record.recordFile))
        #expect(try await fixture.listed().allSatisfy { !$0.isPrunable })
        #expect(try await fixture.inventoryPaths() == ["repo", workspace.path.lastPathComponent])
        let status = try await TempRepository.client.status(in: workspace.path)
        #expect(status.branch == branch)
        let marker = try await fixture.manager.markers.read(in: workspace.path)
        #expect(marker?.cameBackFromTrash == true)
    }

    @Test("Purge erases the folder, drops git's entry and deletes the branch as chosen")
    func purge() async throws {
        let fixture = try await Fixture()
        let workspace = try await fixture.create()
        let branch = try #require(workspace.branch)
        try fixture.repo.write("work.txt", "work\n", in: workspace.path)
        try await fixture.repo.commitAll("unmerged", in: workspace.path)

        let result = await fixture.remove([.remove(workspace.path, force: .none), .deleteBranch(branch, force: true)])
        let record = try #require(result.trashed.first)
        #expect(record.deleteBranch == .force)
        #expect(try await fixture.branchExists(branch))

        let failures = await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(600))).failures
        #expect(failures.isEmpty)
        #expect(!Self.exists(record.trashedFolder) && !Self.exists(record.recordFile))
        #expect(!Self.exists(record.gitdir))
        #expect(try await fixture.listed().count == 1)
        #expect(try await !fixture.branchExists(branch))
    }

    @Test("A branch that got commits after Delete stays at the purge")
    func purgeKeepsMovedBranch() async throws {
        let fixture = try await Fixture()
        let workspace = try await fixture.create()
        let branch = try #require(workspace.branch)
        let result = await fixture.remove([.remove(workspace.path, force: .none), .deleteBranch(branch, force: true)])
        #expect(result.trashed.count == 1)
        try fixture.repo.write("later.txt", "later\n")
        let later = try await fixture.repo.commitAll("later")
        try await fixture.repo.git("update-ref", "refs/heads/\(branch)", later)

        let failures = await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(600))).failures
        #expect(failures.first?.reason.contains("new commits") == true)
        #expect(try await fixture.branchExists(branch))
    }

    @Test("A branch that got commits between the Delete check and the trash stays at the purge")
    func purgeKeepsBranchMovedBeforeTrash() async throws {
        let fixture = try await Fixture()
        let workspace = try await fixture.create()
        let branch = try #require(workspace.branch)
        let checked = try await fixture.repo.git("rev-parse", "HEAD", in: workspace.path)
        try fixture.repo.write("late.txt", "late\n", in: workspace.path)
        try await fixture.repo.commitAll("late", in: workspace.path)

        let result = await fixture.remove(
            [.remove(workspace.path, force: .none), .deleteBranch(branch, force: true)],
            checkedTips: [branch: checked]
        )
        #expect(result.trashed.count == 1)
        let failures = await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(600))).failures
        #expect(failures.first?.reason.contains("new commits") == true)
        #expect(try await fixture.branchExists(branch))
    }

    @Test("An erased workspace's branch that got commits since the Delete check stays")
    func eraseKeepsMovedBranch() async throws {
        let fixture = try await Fixture(
            trash: WorktreeTrash { _, _ in throw POSIXError(.EXDEV) }
        )
        let workspace = try await fixture.create()
        let branch = try #require(workspace.branch)
        let checked = try await fixture.repo.git("rev-parse", "HEAD", in: workspace.path)
        try fixture.repo.write("late.txt", "late\n", in: workspace.path)
        try await fixture.repo.commitAll("late", in: workspace.path)

        let result = await fixture.remove(
            [.remove(workspace.path, force: .none), .deleteBranch(branch, force: true)],
            checkedTips: [branch: checked]
        )
        #expect(result.trashed.isEmpty)
        #expect(!Self.exists(workspace.path))
        #expect(result.steps.last?.outcome == .failed(reason: "it got new commits"))
        #expect(try await fixture.branchExists(branch))
    }

    @Test("An erased workspace's branch still at the checked tip goes with -D")
    func eraseDeletesBranchAtCheckedTip() async throws {
        let fixture = try await Fixture(
            trash: WorktreeTrash { _, _ in throw POSIXError(.EXDEV) }
        )
        let workspace = try await fixture.create()
        let branch = try #require(workspace.branch)
        try fixture.repo.write("work.txt", "work\n", in: workspace.path)
        let tip = try await fixture.repo.commitAll("unmerged", in: workspace.path)

        let result = await fixture.remove(
            [.remove(workspace.path, force: .none), .deleteBranch(branch, force: true)],
            checkedTips: [branch: tip]
        )
        #expect(result.completed)
        #expect(try await !fixture.branchExists(branch))
    }

    @Test("A folder that cannot be renamed, such as across volumes, is erased as before: no trash, no Undo")
    func crossVolumeFallsBack() async throws {
        let fixture = try await Fixture(
            trash: WorktreeTrash { _, _ in throw POSIXError(.EXDEV) }
        )
        let workspace = try await fixture.create()
        let branch = try #require(workspace.branch)

        let result = await fixture.remove([.remove(workspace.path, force: .none), .deleteBranch(branch, force: false)])
        #expect(result.completed)
        #expect(result.trashed.isEmpty)
        #expect(!Self.exists(workspace.path))
        #expect(try await fixture.listed().count == 1)
        #expect(try await !fixture.branchExists(branch))
        let trash = fixture.root.appending(path: TrashedWorktree.rootTrashFolder)
        #expect(WorktreeTrash.records(in: trash).isEmpty)
    }

    @Test("Undo brings a copy nested in the workspace back into it, both healthy")
    func nestedChildRestored() async throws {
        let fixture = try await Fixture()
        let workspace = try await fixture.create()
        let child = workspace.path.appending(path: ".claude/worktrees/agent-x", directoryHint: .isDirectory)
        try await fixture.repo.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "agent-x",
            child.path(percentEncoded: false),
            in: workspace.path
        )
        try fixture.repo.write(".env", "CHILD=1\n", in: child)

        let result = await fixture.remove([.remove(child, force: .none), .remove(workspace.path, force: .none)])
        #expect(result.trashed.count == 2)
        #expect(!Self.exists(workspace.path) && !Self.exists(child))
        #expect(try await fixture.inventoryPaths() == ["repo"])

        let failures = await fixture.manager.restore(result.trashed.reversed())
        #expect(failures.isEmpty)
        #expect(fixture.repo.read(".env", in: child) == "CHILD=1\n")
        #expect(try await fixture.listed().allSatisfy { !$0.isPrunable })
        #expect(try await TempRepository.client.status(in: child).branch == "agent-x")
    }

    @Test("Undo refuses to replace something that took the old path")
    func undoRefusesTakenPath() async throws {
        let fixture = try await Fixture()
        let workspace = try await fixture.create()
        let result = await fixture.remove([.remove(workspace.path, force: .none)])
        try FileManager.default.createDirectory(at: workspace.path, withIntermediateDirectories: true)

        let failures = await fixture.manager.restore(result.trashed)
        #expect(failures.count == 1)
        let record = try #require(result.trashed.first)
        #expect(Self.exists(record.trashedFolder))
        #expect(await fixture.manager.trashedWorktrees(settings: settings(fixture), projects: []).count == 1)
    }

    // MARK: - Teardown at the purge

    @Test("Delete readies the teardown; the purge runs it in the trashed folder, under its name, with its variables")
    func teardownRunsAtPurge() async throws {
        var fixture = try await Fixture()
        fixture.withTeardown()
        let workspace = try await fixture.create()
        let name = workspace.path.lastPathComponent

        let result = await fixture.remove([.teardown(workspace.path), .remove(workspace.path, force: .none)])
        #expect(result.completed)
        #expect(result.steps.first?.outcome == .teardownAtPurge && result.steps.first?.run == nil)
        #expect(fixture.teardownRan() == nil)
        let record = try #require(result.trashed.first)
        #expect(record.trashedFolder.lastPathComponent == name)
        #expect(record.trashedFolder.deletingLastPathComponent().lastPathComponent == record.entry)
        #expect(record.teardown?.environment["DRAKKAR_WORKSPACE"] == name)
        // The record on disk carries it, for a purge after a relaunch.
        let stored = WorktreeTrash.records(in: URL(filePath: record.trashFolder, directoryHint: .isDirectory))
        #expect(stored.first?.teardown == record.teardown)

        let purged = await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(600)))
        #expect(purged.failures.isEmpty)
        #expect(purged.teardowns.map(\.run.result) == [.succeeded])
        #expect(fixture.teardownRan() == "\(name) \(name) \(name.replacingOccurrences(of: "-", with: "_"))")
        #expect(!Self.exists(record.trashEntry) && !Self.exists(record.recordFile))
        #expect(try await fixture.listed().count == 1)
    }

    @Test("Undo before the purge brings the workspace back with its teardown never run")
    func undoBeforeTeardown() async throws {
        var fixture = try await Fixture()
        fixture.withTeardown()
        let workspace = try await fixture.create()

        let result = await fixture.remove([.teardown(workspace.path), .remove(workspace.path, force: .none)])
        let record = try #require(result.trashed.first)
        #expect(await fixture.manager.restore(result.trashed).isEmpty)
        #expect(fixture.teardownRan() == nil)
        #expect(Self.exists(workspace.path) && !Self.exists(record.trashEntry))
        #expect(try await fixture.listed().allSatisfy { !$0.isPrunable })
    }

    @Test("A failed teardown keeps the entry, marked with its run; run again or erased without it, it goes")
    func failedTeardownStays() async throws {
        var fixture = try await Fixture()
        fixture.withTeardown(exiting: 3)
        let workspace = try await fixture.create()
        let branch = try #require(workspace.branch)
        let result = await fixture.remove([
            .teardown(workspace.path), .remove(workspace.path, force: .none), .deleteBranch(branch, force: true),
        ])

        let purged = await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(600)))
        let failure = try #require(purged.failures.first)
        #expect(failure.record.failedTeardown?.result == .failed(status: 3))
        #expect(purged.teardowns.first?.run == failure.record.failedTeardown)
        #expect(Self.exists(failure.record.trashedFolder) && Self.exists(failure.record.gitdir))
        #expect(try await fixture.branchExists(branch))
        let listed = await fixture.manager.trashedWorktrees(settings: settings(fixture), projects: [])
        #expect(listed.map(\.failedTeardown?.result) == [.failed(status: 3)])
        #expect(try await fixture.inventoryPaths() == ["repo"])

        // Run again fails the same way and stays.
        let again = await fixture.manager.purge(listed, teardown: .run(limit: .seconds(600)))
        #expect(again.failures.count == 1 && Self.exists(failure.record.trashedFolder))

        let erased = await fixture.manager.purge(listed, teardown: .skip)
        #expect(erased.failures.isEmpty && erased.teardowns.isEmpty)
        #expect(!Self.exists(failure.record.trashEntry) && !Self.exists(failure.record.recordFile))
        #expect(try await !fixture.branchExists(branch))
    }

    @Test("A teardown that does not end is stopped with its children at the limit and kept as failed")
    func endlessTeardownStops() async throws {
        var fixture = try await Fixture()
        let pidFile = fixture.repo.url.deletingLastPathComponent().appending(path: "teardown.pid")
        // A child that outlives the shell's SIGTERM unless its whole group goes.
        fixture.preferences.teardownCommand =
            "sleep 600 & echo $! > '\(pidFile.path(percentEncoded: false))'; trap '' TERM; wait"
        let workspace = try await fixture.create()
        let result = await fixture.remove([.teardown(workspace.path), .remove(workspace.path, force: .none)])

        // The limit leaves the shell time to write its child's pid while every other test runs too.
        let purging = Task { await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(5))) }
        // Waits well past the limit, then stops it: a purge that never ends fails the test instead of hanging it.
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(30))
            purging.cancel()
        }
        let done = await purging.value
        let stoppedByWatchdog = purging.isCancelled
        watchdog.cancel()
        #expect(!stoppedByWatchdog, "the purge waited for the teardown until the test stopped it")
        let failure = try #require(done.failures.first)
        #expect(failure.record.failedTeardown?.result == .cancelled)
        #expect(Self.exists(failure.record.trashedFolder))
        let written = try String(contentsOf: pidFile, encoding: .utf8)
        let pid = try #require(Int32(written.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) != 0)
    }

    @Test("A folder erased instead of trashed runs its teardown right before")
    func erasedFolderRunsTeardown() async throws {
        var fixture = try await Fixture(trash: WorktreeTrash { _, _ in throw POSIXError(.EXDEV) })
        fixture.withTeardown()
        let workspace = try await fixture.create()

        let result = await fixture.remove([.teardown(workspace.path), .remove(workspace.path, force: .none)])
        #expect(result.completed && result.trashed.isEmpty)
        #expect(result.steps.map(\.outcome).contains { if case .teardown(.finished) = $0 { true } else { false } })
        #expect(result.steps.compactMap(\.run).map(\.result) == [.succeeded])
        #expect(fixture.teardownRan()?.hasPrefix(workspace.path.lastPathComponent) == true)
        #expect(!Self.exists(workspace.path))
    }

    @Test("A record changed in the trash, or one Drakkar never readied, runs no teardown and stays")
    func plantedTeardownRefused() async throws {
        var fixture = try await Fixture()
        fixture.withTeardown()
        let workspace = try await fixture.create()
        let result = await fixture.remove([.teardown(workspace.path), .remove(workspace.path, force: .none)])
        var record = try #require(result.trashed.first)
        let planted = fixture.repo.url.deletingLastPathComponent().appending(path: "planted.txt")
        record.teardown?.command = "touch '\(planted.path(percentEncoded: false))'"
        try WorktreeTrash.save(record)

        let purged = await fixture.manager.purge([record], teardown: .run(limit: .seconds(600)))
        #expect(purged.teardowns.isEmpty)
        #expect(purged.failures.first?.reason.contains("not one Drakkar readied") == true)
        #expect(!Self.exists(planted) && fixture.teardownRan() == nil)
        #expect(Self.exists(record.trashedFolder) && Self.exists(record.recordFile))
        // Another Drakkar's data folder knows nothing of it either.
        let other = GitWorktreeManager(
            git: TempRepository.client,
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            runner: TempRepository.appRunner,
            shell: "/bin/sh"
        )
        #expect(await other.purge(result.trashed, teardown: .run(limit: .seconds(600))).teardowns.isEmpty)
        #expect(fixture.teardownRan() == nil)
    }

    @Test("A link put in place of the trashed folder runs no teardown, and the purge leaves what it points to")
    func linkedFolderRefused() async throws {
        var fixture = try await Fixture()
        fixture.withTeardown()
        let workspace = try await fixture.create()
        let result = await fixture.remove([.teardown(workspace.path), .remove(workspace.path, force: .none)])
        let record = try #require(result.trashed.first)
        let elsewhere = fixture.repo.url.deletingLastPathComponent().appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data("keep\n".utf8).write(to: elsewhere.appending(path: "keep.txt"))
        try FileManager.default.removeItem(at: record.trashedFolder)
        try FileManager.default.createSymbolicLink(at: record.trashedFolder, withDestinationURL: elsewhere)

        let purged = await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(600)))
        let failure = try #require(purged.failures.first)
        #expect(failure.record.failedTeardown?.result == .couldNotStart(reason: "the folder is no longer in the trash"))
        #expect(fixture.teardownRan() == nil)

        let erased = await fixture.manager.purge([failure.record], teardown: .skip)
        #expect(erased.failures.isEmpty)
        #expect(Self.exists(elsewhere.appending(path: "keep.txt")) && !Self.exists(record.trashEntry))
    }

    @Test("A record naming a folder outside its own entry is not read")
    func recordOutsideTrashIgnored() async throws {
        let fixture = try await Fixture()
        let workspace = try await fixture.create()
        let result = await fixture.remove([.remove(workspace.path, force: .none)])
        var record = try #require(result.trashed.first)
        let trash = URL(filePath: record.trashFolder, directoryHint: .isDirectory)
        record.entry = "../../repo"
        try record.encoded().write(to: trash.appending(path: "x.json"))
        #expect(WorktreeTrash.records(in: trash).count == 1)
    }

    @Test("A teardown that passed is not run again when the erase fails; a second purge finishes the entry")
    func teardownRunsOnce() async throws {
        var fixture = try await Fixture()
        fixture.preferences.teardownCommand =
            "echo ran >> '\(fixture.teardownMark.path(percentEncoded: false))'"
        let workspace = try await fixture.create()
        let result = await fixture.remove([.teardown(workspace.path), .remove(workspace.path, force: .none)])
        let record = try #require(result.trashed.first)
        let locked = record.trashedFolder.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data().write(to: locked.appending(path: "file"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: locked.path(percentEncoded: false)
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: locked.path(percentEncoded: false)
            )
        }

        let first = await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(600)))
        #expect(first.failures.count == 1 && first.teardowns.count == 1)
        #expect(WorktreeTrash.reread(record)?.teardown == nil)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: locked.path(percentEncoded: false)
        )
        let second = await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(600)))
        #expect(second.failures.isEmpty && second.teardowns.isEmpty)
        #expect(fixture.teardownRan() == "ran\n")
        #expect(!Self.exists(record.trashEntry) && !Self.exists(record.recordFile))

        // Once it is gone, another purge of the same record does nothing and leaves no record behind.
        let again = await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(600)))
        #expect(again.failures.isEmpty && again.teardowns.isEmpty)
        #expect(!Self.exists(record.recordFile))
    }

    @Test("Undo of an entry a purge holds leaves it in the trash, and brings it back once the purge let go")
    func lockedEntryNotRestored() async throws {
        let fixture = try await Fixture()
        let workspace = try await fixture.create()
        let result = await fixture.remove([.remove(workspace.path, force: .none)])
        let record = try #require(result.trashed.first)
        let lock = try #require(WorktreeTrash.lock(record))
        let failures = await fixture.manager.restore(result.trashed)
        WorktreeTrash.release(lock)
        #expect(failures.map(\.reason) == ["A purge is erasing it."])
        #expect(Self.exists(record.trashedFolder) && !Self.exists(workspace.path))

        #expect(await fixture.manager.restore(result.trashed).isEmpty)
        #expect(Self.exists(workspace.path))
    }

    @Test("A purge of an entry another purge holds does nothing")
    func lockedEntrySkipped() async throws {
        var fixture = try await Fixture()
        fixture.withTeardown()
        let workspace = try await fixture.create()
        let result = await fixture.remove([.teardown(workspace.path), .remove(workspace.path, force: .none)])
        let record = try #require(result.trashed.first)
        let lock = try #require(WorktreeTrash.lock(record))
        let purged = await fixture.manager.purge(result.trashed, teardown: .run(limit: .seconds(600)))
        WorktreeTrash.release(lock)
        #expect(purged.teardowns.isEmpty && purged.failures.count == 1)
        #expect(fixture.teardownRan() == nil && Self.exists(record.trashedFolder))
    }

    @Test("Erasing without the trash: a file the readied teardown leaves stops the erase, which says it ran")
    func erasedFolderRecheckedAfterTeardown() async throws {
        var fixture = try await Fixture(trash: WorktreeTrash { _, _ in throw POSIXError(.EXDEV) })
        fixture.preferences.teardownCommand = "touch left.txt"
        let workspace = try await fixture.create()

        let result = await fixture.remove([.teardown(workspace.path), .remove(workspace.path, force: .none)])
        guard case .failed(let reason) = result.steps.last?.outcome else {
            Issue.record("expected the removal to stop, got \(String(describing: result.steps.last))")
            return
        }
        #expect(reason.hasPrefix("left.txt") && reason.hasSuffix("teardown already ran"))
        #expect(Self.exists(workspace.path.appending(path: "left.txt")))
    }

    @Test("A trashed workspace keeps its block of ports until the purge")
    func trashedBlockStaysTaken() async throws {
        let fixture = try await Fixture()
        let workspace = try await fixture.create()
        _ = await fixture.remove([.remove(workspace.path, force: .none)])
        let commonDirs = PortMarkers.commonDirs(under: fixture.root).map { $0.resolvingSymlinksInPath().path }
        let commonDir = try await TempRepository.client.commonDir(in: fixture.repo.url)
        #expect(commonDirs.contains(commonDir.resolvingSymlinksInPath().path))
    }

    @Test("An entry in the old layout, <id>-<name> beside its record, still restores and purges")
    func oldLayout() async throws {
        let fixture = try await Fixture()
        var entries: [TrashedWorktree] = []
        for _ in 0..<2 {
            let workspace = try await fixture.create()
            let result = await fixture.remove([.remove(workspace.path, force: .none)])
            let current = try #require(result.trashed.first)
            // As an earlier Drakkar left it: the folder itself named `<id>-<name>`, no teardown.
            try FileManager.default.moveItem(at: current.trashedFolder, to: current.original)
            WorktreeTrash.forget(current, log: DrakkarLog.silent)
            try FileManager.default.removeItem(at: current.trashEntry)
            var old = current
            old.version = 1
            old.entry = "0123abcd-\(current.name)"
            try WorktreeTrash().put(old, log: DrakkarLog.silent)
            entries.append(old)
        }
        let trash = fixture.root.appending(path: TrashedWorktree.rootTrashFolder, directoryHint: .isDirectory)
        #expect(Set(WorktreeTrash.records(in: trash).map(\.entry)) == Set(entries.map(\.entry)))
        #expect(entries.allSatisfy { Self.exists($0.trashedFolder) && $0.trashedFolder == $0.trashEntry })

        #expect(await fixture.manager.restore([entries[0]]).isEmpty)
        #expect(Self.exists(entries[0].original.appending(path: "README.md")))
        let purged = await fixture.manager.purge([entries[1]], teardown: .run(limit: .seconds(600)))
        #expect(purged.failures.isEmpty && purged.teardowns.isEmpty)
        #expect(!Self.exists(entries[1].trashedFolder) && !Self.exists(entries[1].gitdir))
        #expect(WorktreeTrash.records(in: trash).isEmpty)
    }

    private func settings(_ fixture: Fixture) -> Settings {
        var settings = Settings()
        settings.worktreesFolder = fixture.root.path(percentEncoded: false)
        return settings
    }
}
