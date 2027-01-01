import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Delete, Undo and the purge of the trash on real repositories, through `ReviewStore` and `AppStore`.
@Suite("Trash and Undo end to end", .serialized)
@MainActor
struct TrashEndToEndTests {
    // MARK: - Helpers

    /// The trash folder under the workspace root.
    private func trashFolder(_ disk: DiskWorkspaces) -> URL {
        disk.workspacesRoot.appending(path: TrashedWorktree.rootTrashFolder, directoryHint: .isDirectory)
    }

    /// The records waiting in the root's trash.
    private func records(_ disk: DiskWorkspaces) -> [TrashedWorktree] {
        WorktreeTrash.records(in: trashFolder(disk))
    }

    /// Returns the tip of a local branch, `nil` when it is gone.
    private func tip(_ name: String, in repo: URL, disk: DiskWorkspaces) async throws -> String? {
        let listed = try await disk.git("branch", "--list", name, in: repo)
        guard !listed.isEmpty else { return nil }
        return try await disk.git("rev-parse", "refs/heads/\(name)", in: repo)
    }

    /// The `git worktree list --porcelain` block of the worktree at `path`.
    private func listing(of path: URL, in repo: URL, disk: DiskWorkspaces) async throws -> String? {
        let key = PathKey.normalized(path)
        return try await disk.git("worktree", "list", "--porcelain", in: repo)
            .components(separatedBy: "\n\n")
            .first { block in
                block.split(separator: "\n").first.map { PathKey.normalized(URL(filePath: String($0.dropFirst(9)))) }
                    == key
            }
    }

    /// Deletes `workspace` through the dialog with `choice` adjusted by `adjust`, and returns the notice's Undo.
    @discardableResult
    private func delete(
        _ workspace: WorkspaceModel,
        in project: ProjectStore,
        disk: DiskWorkspaces,
        adjust: (inout RemovalChoice) -> Void = { _ in }
    ) async throws -> DeleteUndo? {
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        var choice = try review.deleteDialog().defaultChoice
        adjust(&choice)
        await review.finish.runDelete(choice: choice)
        guard case .deleted(_, _, _, _, let undo) = review.notice else {
            Issue.record("expected a deleted notice, got \(String(describing: review.notice))")
            return nil
        }
        return undo
    }

    private func isFailure(_ notice: ReviewNotice?) -> Bool {
        if case .failure = notice { true } else { false }
    }

    // MARK: - Undo

    @Test("Delete moves the workspace to <root>/.trash, hidden but registered; Undo brings back all of it")
    func undoRestoresEverything() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "undo")
        let path = workspace.path
        try disk.write(".gitignore", ".env\n", in: path)
        try disk.write("work.txt", "work\n", in: path)
        let head = try await disk.commitAll("work", in: path)
        try disk.write(".env", "SECRET=1\n", in: path)
        let marker = try #require(try await TestMarkers(git: disk.client).read(in: path))
        project.tabState.addTab(in: path, kind: .shell, start: nil)
        #expect(project.tabs(for: workspace).count == 2)

        let undo = try await delete(workspace, in: project, disk: disk) {
            $0.confirmedLosingWork = true
            $0.deleteBranch = .force
        }
        #expect(!disk.exists(path))
        #expect(project.tabs.allSatisfy { PathKey.normalized($0.workspacePath) != PathKey.normalized(path) })
        #expect(!project.workspaces.contains { PathKey.normalized($0.path) == PathKey.normalized(path) })
        let record = try #require(records(disk).first)
        #expect(records(disk).count == 1)
        #expect(disk.exists(record.trashedFolder.appending(path: "work.txt")))
        #expect(record.deleteBranch == .force)
        #expect(record.branchTip == head)
        // Registered still, so Undo has an entry to come back to; the branch waits for the purge.
        #expect(try await listing(of: path, in: repo, disk: disk)?.contains("prunable") == true)
        #expect(try await tip("feature/undo", in: repo, disk: disk) == head)

        await disk.center.store(for: project).finish.undoDelete(try #require(undo))
        #expect(disk.exists(path.appending(path: "work.txt")))
        #expect(disk.exists(path.appending(path: ".env")))
        #expect(records(disk).isEmpty)
        #expect(!disk.exists(record.gitdir.appending(path: TrashedWorktree.markFileName)))
        let listed = try #require(try await listing(of: path, in: repo, disk: disk))
        #expect(!listed.contains("prunable"))
        #expect(listed.contains("branch refs/heads/feature/undo"))
        #expect(try await disk.git("status", "--porcelain", in: path).isEmpty)
        #expect(try await tip("feature/undo", in: repo, disk: disk) == head)
        let restored = try #require(try await TestMarkers(git: disk.client).read(in: path))
        var expected = marker
        expected.cameBackFromTrash = true
        #expect(restored == expected)
        let model = try #require(project.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(path) })
        #expect(model.kind == .workspace)
        #expect(model.branch == "feature/undo")
        #expect(model.availability == .present)
        // As designed: no tab reopens, the user picks the workspace up from the sidebar.
        #expect(project.tabs(for: model).isEmpty)

        // Undo ended the batch: the purge has nothing of it, a second Undo is refused.
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(disk.exists(path.appending(path: "work.txt")))
        #expect(try await tip("feature/undo", in: repo, disk: disk) == head)
        let review = disk.center.store(for: project)
        await review.finish.undoDelete(try #require(undo))
        #expect(isFailure(review.notice))
        #expect(disk.exists(path.appending(path: "work.txt")))
    }

    @Test("Delete of a workspace whose machine cannot be asked what runs in it is refused, the folder kept")
    func deleteUncheckedIsRefused() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "unchecked")
        let review = disk.center.store(for: project)

        disk.occupancy.unreached.withLock { $0 = true }
        await review.finish.beginDelete(workspace)
        guard case .failure(let title, let detail) = review.notice else {
            Issue.record("expected a refusal, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "\(workspace.name) not deleted")
        #expect(detail == "Not connected — couldn't check what runs in it.")
        #expect(disk.exists(workspace.path))
        #expect(records(disk).isEmpty)
    }

    @Test("An Undo that did not reach the machine moves nothing and stays offered: the next Undo brings it back")
    func undoNotReachedStaysOffered() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "offline")
        let path = workspace.path
        let undo = try #require(try await delete(workspace, in: project, disk: disk))
        let review = disk.center.store(for: project)

        disk.removals.nextRestoreUnreached.withLock { $0 = true }
        await review.finish.undoDelete(undo)
        guard case .deleted(let title, _, .notRestored, _, let offered) = review.notice else {
            Issue.record("expected Undo offered again, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "\(undo.name) not restored")
        #expect(offered == undo)
        #expect(disk.app.workspaceTrash.trash.holds(undo.batch))
        #expect(!disk.exists(path))
        #expect(records(disk).count == 1)

        await review.finish.undoDelete(undo)
        #expect(disk.exists(path))
        #expect(!disk.app.workspaceTrash.trash.keeps(undo.batch))
        #expect(records(disk).isEmpty)
    }

    @Test("A restored workspace deletes and purges again like any other")
    func deleteAgainAfterUndo() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "again")
        let path = workspace.path
        let undo = try #require(try await delete(workspace, in: project, disk: disk))
        await disk.center.store(for: project).finish.undoDelete(undo)
        let model = try #require(project.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(path) })

        let second = try await delete(model, in: project, disk: disk)
        #expect(second != nil && second?.batch != undo.batch)
        #expect(!disk.exists(path))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(records(disk).isEmpty)
        #expect(try await disk.listedWorktrees(in: repo).count == 1)
        #expect(disk.gitdirEntries(in: repo).isEmpty)
        // No commits of its own: "when merged" deletes the branch with -d.
        #expect(try await tip("feature/again", in: repo, disk: disk) == nil)
    }

    @Test("Undo of one Delete leaves another Delete's folder in the trash for its own purge")
    func undoIsPerDelete() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let first = try await disk.newWorkspace(in: project, type: "feature", name: "first")
        let second = try await disk.newWorkspace(in: project, type: "feature", name: "second")
        let (firstPath, secondPath) = (first.path, second.path)
        let undo = try #require(try await delete(first, in: project, disk: disk))
        try await delete(second, in: project, disk: disk)
        #expect(records(disk).count == 2)

        await disk.center.store(for: project).finish.undoDelete(undo)
        #expect(disk.exists(firstPath))
        #expect(!disk.exists(secondPath))
        #expect(records(disk).map(\.name) == [secondPath.lastPathComponent])
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(records(disk).isEmpty)
        #expect(try await tip("feature/first", in: repo, disk: disk) != nil)
        #expect(try await tip("feature/second", in: repo, disk: disk) == nil)
        #expect(try await disk.listedWorktrees(in: repo).count == 2)
    }

    // MARK: - Purge

    @Test("The purge erases the folder and git's entry, deletes a merged branch, keeps one the user kept")
    func purgeAfterWindow() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let merged = try await disk.newWorkspace(in: project, type: "feature", name: "merged")
        try disk.write("merged.txt", "m\n", in: merged.path)
        try await disk.commitAll("merged", in: merged.path)
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge", "feature/merged", in: repo)
        let kept = try await disk.newWorkspace(in: project, type: "feature", name: "kept")
        try disk.write("kept.txt", "k\n", in: kept.path)
        let keptTip = try await disk.commitAll("kept", in: kept.path)
        await project.refreshGit()
        let (mergedPath, keptPath) = (merged.path, kept.path)

        try await delete(merged, in: project, disk: disk)
        try await delete(kept, in: project, disk: disk) {
            $0.confirmedLosingWork = true
            $0.deleteBranch = .keep
        }
        #expect(records(disk).count == 2)
        #expect(try await tip("feature/merged", in: repo, disk: disk) != nil)

        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(!disk.exists(mergedPath) && !disk.exists(keptPath))
        #expect(records(disk).isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: trashFolder(disk).path)) ?? [] == [])
        #expect(disk.gitdirEntries(in: repo).isEmpty)
        #expect(try await disk.listedWorktrees(in: repo).count == 1)
        #expect(try await tip("feature/merged", in: repo, disk: disk) == nil)
        #expect(try await tip("feature/kept", in: repo, disk: disk) == keptTip)
        await project.refreshGit()
        #expect(project.workspaces.isEmpty)
    }

    @Test(
        "Delete that loses the branch takes the branches of the agents' copies inside at the purge; without it they stay"
    )
    func purgeCopyBranchesWithLostBranch() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let review = disk.center.store(for: project)
        for (name, losesBranch) in [("lost", true), ("kept", false)] {
            let workspace = try await disk.newWorkspace(in: project, type: "feature", name: name)
            try disk.write("\(name).txt", "w\n", in: workspace.path)
            try await disk.commitAll(name, in: workspace.path)
            let copy = workspace.path.appending(path: ".claude/worktrees/agent-\(name)", directoryHint: .isDirectory)
            let copyBranch = "drakkar/agent-\(name)"
            let folder = copy.path(percentEncoded: false)
            try await disk.git("worktree", "add", "--quiet", "-b", copyBranch, folder, in: workspace.path)
            try disk.write("copy.txt", "c\n", in: copy)
            try await disk.commitAll("copy of \(name)", in: copy)
            await project.refreshGit()

            await review.finish.beginDelete(workspace)
            // The tick counts the copy's commit with the workspace's own.
            #expect(try review.deleteDialog().lostWithBranch == 2)
            review.closeDialog()
            try await delete(workspace, in: project, disk: disk) {
                guard losesBranch else { return }
                $0.confirmedLosingWork = true
                $0.deleteBranch = .force
            }
            #expect(!disk.exists(copy))
            await disk.app.workspaceTrash.trash.purgeWaiting()
            #expect((try await tip("feature/\(name)", in: repo, disk: disk) == nil) == losesBranch)
            #expect((try await tip(copyBranch, in: repo, disk: disk) == nil) == losesBranch)
        }
    }

    @Test("A merged branch main no longer holds at the purge stays: -d refuses it")
    func purgeKeepsBranchMainDropped() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "undone")
        try disk.write("undone.txt", "u\n", in: workspace.path)
        let head = try await disk.commitAll("undone", in: workspace.path)
        // A count sees the branch ahead first, so the merge below is noticed as one from a terminal.
        await project.refreshGit()
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge", "feature/undone", in: repo)
        await project.refreshGit()
        try await delete(workspace, in: project, disk: disk)
        #expect(records(disk).first?.deleteBranch == .merged)

        try await disk.git("reset", "--quiet", "--hard", "HEAD~1", in: repo)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(records(disk).isEmpty)
        #expect(try await tip("feature/undone", in: repo, disk: disk) == head)
    }

    @Test("A squash at the verified tip loses its branch with -D at the purge, unless main dropped the squash")
    func squashPurge() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let review = disk.center.store(for: project)
        for (name, dropSquash) in [("kept-squash", true), ("gone-squash", false)] {
            let workspace = try await disk.newWorkspace(in: project, type: "feature", name: name)
            // Two commits: a squash of one commit within the same second is that very commit, already in main.
            try disk.write("\(name).txt", "s\n", in: workspace.path)
            try await disk.commitAll(name, in: workspace.path)
            try disk.write("\(name).txt", "s2\n", in: workspace.path)
            let head = try await disk.commitAll("\(name) 2", in: workspace.path)
            await review.finish.beginMerge(workspace)
            await review.finish.runMerge(.squash, deleteAfter: true)
            #expect(!disk.exists(workspace.path))
            #expect(records(disk).first?.deleteBranch == .force)
            if dropSquash {
                try await disk.git("reset", "--quiet", "--hard", "HEAD~1", in: repo)
            }
            await disk.app.workspaceTrash.trash.purgeWaiting()
            #expect(records(disk).isEmpty)
            // Its commits are nowhere else once main dropped the squash.
            #expect(try await tip("feature/\(name)", in: repo, disk: disk) == (dropSquash ? head : nil))
        }
    }

    @Test("Merge with Delete offers Undo on the merged notice: the workspace comes back, the merge stays")
    func undoAfterMergeWithDelete() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "merged")
        let path = workspace.path
        try disk.write("merged.txt", "m\n", in: path)
        let head = try await disk.commitAll("merged", in: path)
        let review = disk.center.store(for: project)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(!disk.exists(path))
        guard case .merged(let name, _, _, _, let deleted, _, let undo, _, _, _) = review.notice else {
            Issue.record("expected the merged notice, got \(String(describing: review.notice))")
            return
        }
        #expect(name == "merged")
        #expect(deleted)
        let merge = try await disk.git("rev-parse", "HEAD", in: repo)

        await review.finish.undoDelete(try #require(undo))
        #expect(!isFailure(review.notice))
        #expect(disk.exists(path.appending(path: "merged.txt")))
        #expect(records(disk).isEmpty)
        #expect(try await tip("feature/merged", in: repo, disk: disk) == head)
        #expect(project.workspaces.contains { PathKey.normalized($0.path) == PathKey.normalized(path) })
        // Undo takes back the Delete only: main keeps the merge commit.
        #expect(try await disk.git("rev-parse", "HEAD", in: repo) == merge)
        #expect(disk.exists(repo.appending(path: "merged.txt")))
    }

    // MARK: - Relaunch

    @Test("Quit with a Delete in the trash: after relaunch it stays hidden, Undo is over, the sweep purges it at once")
    func relaunchResumesPurge() async throws {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let repo = disk.repo()
        var project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "later")
        let path = workspace.path
        let other = try await disk.newWorkspace(in: project, type: "feature", name: "other")
        let undo = try #require(try await delete(workspace, in: project, disk: disk))
        var record = try #require(records(disk).first)
        // Records keep whole seconds: the Delete lands before the relaunch, as it would outside a test.
        record.deletedAt -= 10
        try WorktreeTrash.save(record)

        await disk.relaunch()
        project = try #require(disk.app.appWindows.project(at: repo))
        await project.refreshGit()
        // Nothing lost: the folder, git's entry and the branch wait for the purge.
        #expect(disk.exists(record.trashedFolder))
        #expect(records(disk).count == 1)
        #expect(try await tip("feature/later", in: repo, disk: disk) != nil)
        #expect(project.workspaces.map(\.path) == [other.path])
        let review = disk.center.store(for: project)
        await review.finish.undoDelete(undo)
        #expect(isFailure(review.notice))
        #expect(!disk.exists(path))

        // Another Drakkar using the same trash may still offer its Undo: the host's sweep leaves it.
        let root = project.watch.worktreeLayout?.root
        await disk.app.workspaceTrash.trash.sweep(root: root, projects: [repo])
        #expect(disk.exists(record.trashedFolder))
        // Left by an earlier run, it does not wait for the age entries of this run wait for.
        record.deletedAt -= TimeInterval(TrashKeeper.undoWindow.components.seconds)
        try WorktreeTrash.save(record)
        await disk.app.workspaceTrash.trash.sweep(root: root, projects: [repo])
        #expect(!disk.exists(record.trashedFolder))
        #expect(records(disk).isEmpty)
        #expect(disk.gitdirEntries(in: repo).count == 1)
        #expect(try await disk.listedWorktrees(in: repo).count == 2)
        #expect(try await tip("feature/later", in: repo, disk: disk) == nil)
        await project.refreshGit()
        #expect(project.workspaces.map(\.path) == [other.path])
    }

    // MARK: - Parent with kept children

    @Test("Deleting a parent keeps its child top-level; Undo nests it again; the purge leaves it alone")
    func parentWithKeptChild() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "parent")
        try disk.write("parent.txt", "p\n", in: parent.path)
        try await disk.commitAll("parent", in: parent.path)
        let child = try await disk.newWorkspace(in: project, type: "feature", name: "child", base: "feature/parent")
        try disk.write("child.txt", "c\n", in: child.path)
        let childTip = try await disk.commitAll("child", in: child.path)
        let markers = TestMarkers(git: disk.client)
        let parentMarker = try #require(try await markers.read(in: parent.path))
        var marker = try #require(try await markers.read(in: child.path))
        marker.parent = parent.path.path(percentEncoded: false)
        marker.parentID = parentMarker.id
        marker.parentBranch = parent.branch
        try await markers.write(marker, in: child.path)
        await project.refreshGit()
        #expect(project.children(of: parent).map(\.path) == [child.path])
        let parentPath = parent.path

        let undo = try #require(
            try await delete(parent, in: project, disk: disk) {
                $0.confirmedLosingWork = true
                $0.deleteBranch = .force
            }
        )
        #expect(disk.exists(child.path))
        #expect(project.topLevelWorkspaces.map(\.path) == [child.path])
        #expect(project.parentWorkspace(of: child) == nil)

        await disk.center.store(for: project).finish.undoDelete(undo)
        let restored = try #require(
            project.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(parentPath) }
        )
        #expect(project.children(of: restored).map(\.path) == [child.path])
        #expect(project.parentWorkspace(of: child) === restored)

        try await delete(restored, in: project, disk: disk) {
            $0.confirmedLosingWork = true
            $0.deleteBranch = .force
        }
        await disk.app.workspaceTrash.trash.purgeWaiting()
        await project.refreshGit()
        #expect(!disk.exists(parentPath))
        #expect(try await tip("feature/parent", in: repo, disk: disk) == nil)
        #expect(disk.exists(child.path.appending(path: "child.txt")))
        #expect(try await tip("feature/child", in: repo, disk: disk) == childTip)
        #expect(project.workspaces.map { PathKey.normalized($0.path) } == [PathKey.normalized(child.path)])
        #expect(try await markers.read(in: child.path)?.parentID == parentMarker.id)
    }

    @Test("A child merged into its parent keeps its branch at the purge once the parent dropped the merge")
    func mergedIntoParentThenDropped() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "parent")
        let child = try await disk.newWorkspace(in: project, type: "feature", name: "child", base: "feature/parent")
        try disk.write("child.txt", "c\n", in: child.path)
        let childTip = try await disk.commitAll("child", in: child.path)
        let markers = TestMarkers(git: disk.client)
        var marker = try #require(try await markers.read(in: child.path))
        marker.parent = parent.path.path(percentEncoded: false)
        marker.parentID = try await markers.read(in: parent.path)?.id
        marker.parentBranch = parent.branch
        try await markers.write(marker, in: child.path)
        await project.refreshGit()

        let review = disk.center.store(for: project)
        await review.finish.beginMerge(child)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(!disk.exists(child.path))
        let record = try #require(records(disk).first)
        #expect(record.deleteBranch == .force)
        #expect(record.mergedInto == "feature/parent")

        try await disk.git("reset", "--quiet", "--hard", "HEAD~1", in: parent.path)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(records(disk).isEmpty)
        #expect(try await tip("feature/child", in: repo, disk: disk) == childTip)
    }

    // MARK: - Another volume, folders gone

    @Test("A folder that cannot be renamed into the trash is erased at once: no record, no Undo")
    func otherVolumeErases() async throws {
        let disk = try await DiskWorkspaces(mover: { _, _ in throw POSIXError(.EXDEV) })
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "far")
        let path = workspace.path
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        #expect(!disk.exists(path))
        #expect(records(disk).isEmpty)
        #expect(disk.gitdirEntries(in: repo).isEmpty)
        #expect(try await tip("feature/far", in: repo, disk: disk) == nil)
        if case .deleted(_, _, _, _, .some) = review.notice {
            Issue.record("an erased folder offers no Undo")
        }
        await project.refreshGit()
        #expect(project.workspaces.isEmpty)
    }

    @Test("A trashed folder removed by hand: Undo says so, the sweep still drops git's entry and the branch")
    func trashedFolderGone() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "gone")
        let path = workspace.path
        let undo = try #require(try await delete(workspace, in: project, disk: disk))
        let record = try #require(records(disk).first)
        try FileManager.default.removeItem(at: record.trashedFolder)

        let review = disk.center.store(for: project)
        await review.finish.undoDelete(undo)
        guard case .failure(_, let detail) = review.notice else {
            Issue.record("expected a failure notice, got \(String(describing: review.notice))")
            return
        }
        #expect(detail.contains("no longer in the trash"))
        #expect(!disk.exists(path))

        // An entry of this run waits the longer age: its Delete may still be writing records.
        let root = project.watch.worktreeLayout?.root
        await disk.app.workspaceTrash.trash.sweep(root: root, projects: [repo])
        #expect(records(disk).count == 1)
        var older = record
        older.deletedAt -= 601
        try WorktreeTrash.save(older)
        await disk.app.workspaceTrash.trash.sweep(root: root, projects: [repo])
        #expect(records(disk).isEmpty)
        #expect(disk.gitdirEntries(in: repo).isEmpty)
        #expect(try await disk.listedWorktrees(in: repo).count == 1)
        #expect(try await tip("feature/gone", in: repo, disk: disk) == nil)
    }

    @Test("Undo refuses a taken path and keeps the folder in the trash; a later Undo-less purge still runs")
    func undoPathTaken() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "taken")
        let path = workspace.path
        let undo = try #require(try await delete(workspace, in: project, disk: disk))
        let record = try #require(records(disk).first)
        try disk.write("other.txt", "someone else\n", in: path)

        let review = disk.center.store(for: project)
        await review.finish.undoDelete(undo)
        #expect(isFailure(review.notice))
        #expect(disk.exists(record.trashedFolder))
        #expect(disk.exists(path.appending(path: "other.txt")))
        #expect(records(disk).count == 1)
    }

    @Test("A folder gone between the dialog and the confirmation: nothing is trashed, Forget drops it")
    func folderGoneBeforeConfirm() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "vanished")
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let choice = try review.deleteDialog().defaultChoice
        try FileManager.default.removeItem(at: workspace.path)

        await review.finish.runDelete(choice: choice)
        #expect(isFailure(review.notice))
        #expect(records(disk).isEmpty)
        #expect(try await tip("feature/vanished", in: repo, disk: disk) != nil)
        await project.refreshGit()
        #expect(workspace.availability == .missing)
        await project.worktrees.forgetMissing(workspace)
        #expect(disk.gitdirEntries(in: repo).isEmpty)
        #expect(project.workspaces.isEmpty)
    }
}
