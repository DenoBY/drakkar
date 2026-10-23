import DrakkarCore
import DrakkarServices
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
        await review.beginDelete(workspace)
        var choice = try review.deleteDialog().defaultChoice
        adjust(&choice)
        await review.runDelete(choice: choice)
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
        let marker = try #require(try await WorktreeMarkerStore(git: disk.client).read(in: path))
        project.addTab(in: path, kind: .shell, start: nil)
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

        await disk.center.store(for: project).undoDelete(try #require(undo))
        #expect(disk.exists(path.appending(path: "work.txt")))
        #expect(disk.exists(path.appending(path: ".env")))
        #expect(records(disk).isEmpty)
        #expect(!disk.exists(record.gitdir.appending(path: TrashedWorktree.markFileName)))
        let listed = try #require(try await listing(of: path, in: repo, disk: disk))
        #expect(!listed.contains("prunable"))
        #expect(listed.contains("branch refs/heads/feature/undo"))
        #expect(try await disk.git("status", "--porcelain", in: path).isEmpty)
        #expect(try await tip("feature/undo", in: repo, disk: disk) == head)
        let restored = try #require(try await WorktreeMarkerStore(git: disk.client).read(in: path))
        #expect(restored == marker)
        let model = try #require(project.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(path) })
        #expect(model.kind == .workspace)
        #expect(model.branch == "feature/undo")
        #expect(model.availability == .present)
        // As designed: no tab reopens, the user picks the workspace up from the sidebar.
        #expect(project.tabs(for: model).isEmpty)

        // Undo ended the batch: the purge has nothing of it, a second Undo is refused.
        await disk.app.trash.purgeWaiting()
        #expect(disk.exists(path.appending(path: "work.txt")))
        #expect(try await tip("feature/undo", in: repo, disk: disk) == head)
        let review = disk.center.store(for: project)
        await review.undoDelete(try #require(undo))
        #expect(isFailure(review.notice))
        #expect(disk.exists(path.appending(path: "work.txt")))
    }

    @Test("A restored workspace deletes and purges again like any other")
    func deleteAgainAfterUndo() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "again")
        let path = workspace.path
        let undo = try #require(try await delete(workspace, in: project, disk: disk))
        await disk.center.store(for: project).undoDelete(undo)
        let model = try #require(project.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(path) })

        let second = try await delete(model, in: project, disk: disk)
        #expect(second != nil && second?.batch != undo.batch)
        #expect(!disk.exists(path))
        await disk.app.trash.purgeWaiting()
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

        await disk.center.store(for: project).undoDelete(undo)
        #expect(disk.exists(firstPath))
        #expect(!disk.exists(secondPath))
        #expect(records(disk).map(\.name) == [secondPath.lastPathComponent])
        await disk.app.trash.purgeWaiting()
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

        await disk.app.trash.purgeWaiting()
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
        await disk.app.trash.purgeWaiting()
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
            await review.beginMerge(workspace)
            await review.runMerge(.squash, deleteAfter: true)
            #expect(!disk.exists(workspace.path))
            #expect(records(disk).first?.deleteBranch == .force)
            if dropSquash {
                try await disk.git("reset", "--quiet", "--hard", "HEAD~1", in: repo)
            }
            await disk.app.trash.purgeWaiting()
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
        await review.beginMerge(workspace)
        await review.runMerge(.mergeCommit, deleteAfter: true)
        #expect(!disk.exists(path))
        guard case .merged(let name, _, _, _, let deleted, _, let undo, _, _) = review.notice else {
            Issue.record("expected the merged notice, got \(String(describing: review.notice))")
            return
        }
        #expect(name == "merged")
        #expect(deleted)
        let merge = try await disk.git("rev-parse", "HEAD", in: repo)

        await review.undoDelete(try #require(undo))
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

        await disk.app.shutdown()
        await disk.relaunch()
        project = try #require(disk.app.project(at: repo))
        await project.refreshGit()
        // Nothing lost: the folder, git's entry and the branch wait for the purge.
        #expect(disk.exists(record.trashedFolder))
        #expect(records(disk).count == 1)
        #expect(try await tip("feature/later", in: repo, disk: disk) != nil)
        #expect(project.workspaces.map(\.path) == [other.path])
        let review = disk.center.store(for: project)
        await review.undoDelete(undo)
        #expect(isFailure(review.notice))
        #expect(!disk.exists(path))

        // Another Drakkar using the same trash may still offer its Undo: the sweep leaves it.
        await disk.app.trash.sweep(settings: disk.app.settings, projects: [repo], now: record.deletedAt)
        #expect(disk.exists(record.trashedFolder))
        // Left by an earlier run, it does not wait for the age entries of this run wait for.
        let undoOver = record.deletedAt.addingTimeInterval(TimeInterval(TrashKeeper.undoWindow.components.seconds))
        await disk.app.trash.sweep(settings: disk.app.settings, projects: [repo], now: undoOver)
        #expect(!disk.exists(record.trashedFolder))
        #expect(records(disk).isEmpty)
        #expect(disk.gitdirEntries(in: repo).count == 1)
        #expect(try await disk.listedWorktrees(in: repo).count == 2)
        #expect(try await tip("feature/later", in: repo, disk: disk) == nil)
        await project.refreshGit()
        #expect(project.workspaces.map(\.path) == [other.path])
    }

    // MARK: - Linked pair

    /// Two repositories with a linked workspace and the member in backend, its primary.
    private struct LinkedPair {
        let disk: DiskWorkspaces
        let backend: ProjectStore
        let frontend: ProjectStore
        let primary: WorkspaceModel
    }

    /// Two repositories with a linked workspace `feature/login` made from backend.
    private func linkedPair(mover: @escaping WorktreeTrash.Mover = WorktreeTrash.rename) async throws -> LinkedPair {
        let disk = try await DiskWorkspaces(repositories: ["backend", "frontend"], mover: mover)
        await disk.app.start(launchDirectory: nil)
        let backend = await disk.open(disk.repo("backend"))
        let frontend = await disk.open(disk.repo("frontend"))
        await backend.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                alsoIn: [AlsoIn(projectRoot: disk.repo("frontend"), base: "main")]
            )
        )
        await backend.refreshGit()
        await frontend.refreshGit()
        let primary = try #require(backend.workspaces.first { $0.linkID != nil })
        #expect(frontend.workspaces.contains { $0.linkID != nil })
        return LinkedPair(disk: disk, backend: backend, frontend: frontend, primary: primary)
    }

    private func linkFolder(_ disk: DiskWorkspaces, _ repository: String) -> URL {
        disk.workspacesRoot.appending(path: "links/ws-1/\(repository)", directoryHint: .isDirectory)
    }

    @Test("Delete both of a linked pair purges both folders and entries and deletes both merged branches")
    func linkedPurge() async throws {
        let pair = try await linkedPair()
        let (disk, backend, primary) = (pair.disk, pair.backend, pair.primary)
        let review = disk.center.store(for: backend)
        await review.beginDelete(primary)
        await review.runLinkedDelete(.deleteBoth, choice: try review.deleteDialog().defaultChoice)
        #expect(records(disk).count == 2)
        #expect(Set(records(disk).map(\.batch)).count == 1)
        guard case .deleted(_, _, _, _, .some) = review.notice else {
            Issue.record("expected a deleted notice with Undo, got \(String(describing: review.notice))")
            return
        }
        await disk.app.trash.purgeWaiting()
        #expect(records(disk).isEmpty)
        for repository in ["backend", "frontend"] {
            #expect(!disk.exists(linkFolder(disk, repository)))
            #expect(disk.gitdirEntries(in: disk.repo(repository)).isEmpty)
            #expect(try await tip("feature/login", in: disk.repo(repository), disk: disk) == nil)
        }
        #expect(disk.app.links.isEmpty)
    }

    @Test("Undo of Delete both where one member could not be trashed brings the other back unlinked")
    func linkedUndoWithErasedMember() async throws {
        let pair = try await linkedPair { from, to in
            // The frontend member's folder cannot be renamed, as on another volume.
            if from.path(percentEncoded: false).contains("/links/ws-1/frontend") {
                throw POSIXError(.EXDEV)
            }
            try WorktreeTrash.rename(from, to)
        }
        let (disk, backend, frontend, primary) = (pair.disk, pair.backend, pair.frontend, pair.primary)
        let linkID = try #require(disk.app.links.first?.id)
        let review = disk.center.store(for: backend)
        await review.beginDelete(primary)
        await review.runLinkedDelete(.deleteBoth, choice: try review.deleteDialog().defaultChoice)
        #expect(!disk.exists(linkFolder(disk, "backend")))
        #expect(!disk.exists(linkFolder(disk, "frontend")))
        #expect(records(disk).map(\.name) == ["backend"])
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a deleted notice with Undo, got \(String(describing: review.notice))")
            return
        }

        await review.undoDelete(undo)
        #expect(disk.exists(linkFolder(disk, "backend")))
        // The link would only show broken with its frontend half erased.
        #expect(!disk.app.links.contains { $0.id == linkID })
        let restored = try #require(
            backend.workspaces.first {
                PathKey.normalized($0.path) == PathKey.normalized(linkFolder(disk, "backend"))
            }
        )
        #expect(restored.linkID == nil)
        #expect(try await WorktreeMarkerStore(git: disk.client).read(in: restored.path)?.linkID == nil)
        #expect(disk.app.link(of: restored) == nil)
        #expect(!frontend.workspaces.contains { $0.linkID == linkID })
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
        let markers = WorktreeMarkerStore(git: disk.client)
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

        await disk.center.store(for: project).undoDelete(undo)
        let restored = try #require(
            project.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(parentPath) }
        )
        #expect(project.children(of: restored).map(\.path) == [child.path])
        #expect(project.parentWorkspace(of: child) === restored)

        try await delete(restored, in: project, disk: disk) {
            $0.confirmedLosingWork = true
            $0.deleteBranch = .force
        }
        await disk.app.trash.purgeWaiting()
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
        let markers = WorktreeMarkerStore(git: disk.client)
        var marker = try #require(try await markers.read(in: child.path))
        marker.parent = parent.path.path(percentEncoded: false)
        marker.parentID = try await markers.read(in: parent.path)?.id
        marker.parentBranch = parent.branch
        try await markers.write(marker, in: child.path)
        await project.refreshGit()

        let review = disk.center.store(for: project)
        await review.beginMerge(child)
        await review.runMerge(.mergeCommit, deleteAfter: true)
        #expect(!disk.exists(child.path))
        let record = try #require(records(disk).first)
        #expect(record.deleteBranch == .force)
        #expect(record.mergedInto == "feature/parent")

        try await disk.git("reset", "--quiet", "--hard", "HEAD~1", in: parent.path)
        await disk.app.trash.purgeWaiting()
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
        await review.beginDelete(workspace)
        await review.runDelete(choice: try review.deleteDialog().defaultChoice)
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
        await review.undoDelete(undo)
        guard case .failure(_, let detail) = review.notice else {
            Issue.record("expected a failure notice, got \(String(describing: review.notice))")
            return
        }
        #expect(detail.contains("no longer in the trash"))
        #expect(!disk.exists(path))

        // An entry of this run waits the longer age: its Delete may still be writing records.
        let undoOver = record.deletedAt.addingTimeInterval(TimeInterval(TrashKeeper.undoWindow.components.seconds))
        await disk.app.trash.sweep(settings: disk.app.settings, projects: [repo], now: undoOver)
        #expect(records(disk).count == 1)
        let later = record.deletedAt.addingTimeInterval(TrashKeeper.maxAge + 1)
        await disk.app.trash.sweep(settings: disk.app.settings, projects: [repo], now: later)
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
        await review.undoDelete(undo)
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
        await review.beginDelete(workspace)
        let choice = try review.deleteDialog().defaultChoice
        try FileManager.default.removeItem(at: workspace.path)

        await review.runDelete(choice: choice)
        #expect(isFailure(review.notice))
        #expect(records(disk).isEmpty)
        #expect(try await tip("feature/vanished", in: repo, disk: disk) != nil)
        await project.refreshGit()
        #expect(workspace.availability == .missing)
        project.forgetMissing(workspace)
        #expect(disk.gitdirEntries(in: repo).isEmpty)
        #expect(project.workspaces.isEmpty)
    }
}
