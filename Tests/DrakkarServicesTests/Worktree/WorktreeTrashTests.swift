import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Worktree trash", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorktreeTrashTests {
    /// A repository with one commit that ignores `.env`, and its workspace root next to it.
    private struct Fixture {
        let repo: TempRepository
        let layout: WorktreeLayout
        let manager: GitWorktreeManager

        var root: URL { repo.sibling("root") }
        var preferences: ProjectPreferences { ProjectPreferences(root: repo.url) }

        init(trash: WorktreeTrash = WorktreeTrash()) async throws {
            repo = try await TempRepository()
            try repo.write(".gitignore", ".env\n")
            try repo.write("README.md", "readme\n")
            try await repo.commitAll("init")
            manager = GitWorktreeManager(
                git: TempRepository.client,
                runner: TempRepository.runner,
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

        func remove(_ steps: [RemovalStep], batch: UUID = UUID()) async -> RemovalResult {
            await manager.remove(
                plan: steps,
                in: repo.url,
                preferences: preferences,
                trash: TrashRequest(root: root, batch: batch)
            )
        }

        func listed() async throws -> [Worktree] {
            try await TempRepository.client.worktrees(in: repo.url)
        }

        func inventoryPaths() async throws -> [String] {
            let inventory = GitWorktreeInventory(
                git: TempRepository.client,
                claudeHome: ClaudeHome(root: repo.sibling("claude")),
                home: repo.sibling("home")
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

        let failures = await fixture.manager.purge(result.trashed)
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

        let failures = await fixture.manager.purge(result.trashed)
        #expect(failures.first?.reason.contains("new commits") == true)
        #expect(try await fixture.branchExists(branch))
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

    private func settings(_ fixture: Fixture) -> Settings {
        var settings = Settings()
        settings.worktreesFolder = fixture.root.path(percentEncoded: false)
        return settings
    }
}
