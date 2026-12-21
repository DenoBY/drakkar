import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Merge of a workspace made from another workspace, on real repositories.
@Suite("Merge into the parent workspace", .serialized)
@MainActor
struct MergeIntoParentTests {
    /// A parent workspace with one commit and a child made from its branch with one commit of its own.
    private struct Family {
        let disk: DiskWorkspaces
        let repo: URL
        let project: ProjectStore
        let parent: WorkspaceModel
        let child: WorkspaceModel
        let review: ReviewStore
    }

    private func family(task: String?, createdBy: WorkspaceCreator) async throws -> Family {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "parent")
        try disk.write("parent.txt", "p\n", in: parent.path)
        try await disk.commitAll("parent work", in: parent.path)
        let child = try await disk.newWorkspace(in: project, type: "feature", name: "child", base: "feature/parent")
        try disk.write("child.txt", "c\n", in: child.path)
        try await disk.commitAll("child work", in: child.path)
        // The marker as a child workspace gets it when it is made.
        let markers = TestMarkers(git: disk.client)
        var marker = try #require(try await markers.read(in: child.path))
        marker.parent = parent.path.path(percentEncoded: false)
        marker.parentBranch = parent.branch
        marker.task = task
        marker.createdBy = createdBy
        try await markers.write(marker, in: child.path)
        await project.refreshGit()
        return Family(
            disk: disk,
            repo: repo,
            project: project,
            parent: parent,
            child: child,
            review: disk.center.store(for: project)
        )
    }

    private func mergeDialog(_ review: ReviewStore) throws -> MergeFacts {
        guard case .merge(let facts) = review.dialog else { throw CancellationError() }
        return facts
    }

    @Test("A child merges into its parent's branch in the parent's folder, the message one line without the task")
    func mergesIntoParent() async throws {
        let family = try await family(task: "Build the login form", createdBy: .agent)
        let disk = family.disk
        let review = family.review
        let target = review.mergeTarget(of: family.child)
        #expect(target == MergeTarget(branch: "feature/parent", folder: family.parent.path, isParent: true))
        #expect(target.name == "parent")

        await review.finish.beginMerge(family.child)
        let facts = try mergeDialog(review)
        #expect(facts.target == "feature/parent")
        #expect(facts.commits.map(\.subject) == ["child work"])
        #expect(facts.refusal == nil)
        let expected = "Merge feature/child: child work"
        #expect(review.mergeMessage == expected)

        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(try await disk.git("log", "-1", "--format=%B", in: family.parent.path) == expected)
        let childHead = try await disk.git("rev-parse", "feature/child", in: family.repo)
        #expect(try await disk.git("rev-parse", "HEAD^2", in: family.parent.path) == childHead)
        #expect(try await disk.git("log", "-1", "--format=%s", "main", in: family.repo) == "initial")
        let merge = try await disk.git("rev-parse", "HEAD", in: family.parent.path)
        #expect(
            review.notice
                == .merged(
                    name: family.child.name,
                    target: "parent",
                    commits: 1,
                    files: 1,
                    workspaceDeleted: false,
                    stash: nil,
                    commit: merge
                )
        )
    }

    @Test("An edited message is the merge commit's")
    func editedMessage() async throws {
        let family = try await family(task: nil, createdBy: .user)
        let review = family.review
        await review.finish.beginMerge(family.child)
        #expect(review.mergeMessage == "Merge feature/child: child work")
        review.mergeMessage = "Bring the child in"
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(try await family.disk.git("log", "-1", "--format=%B", in: family.parent.path) == "Bring the child in")
    }

    @Test("A parent with uncommitted changes refuses the merge and nothing is stashed")
    func dirtyParentRefuses() async throws {
        let family = try await family(task: nil, createdBy: .agent)
        let disk = family.disk
        let review = family.review
        let parentHead = try await disk.git("rev-parse", "HEAD", in: family.parent.path)
        try disk.write("wip.txt", "agent at work\n", in: family.parent.path)

        await review.finish.beginMerge(family.child)
        #expect(try mergeDialog(review).refusal == .parentHasUncommittedChanges)
        #expect(try mergeDialog(review).uncommittedInTarget == 1)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        let reason = MergeRefusal.parentHasUncommittedChanges.reason
        #expect(review.notice == .failure(title: "Nothing merged", detail: reason))
        #expect(try await disk.git("rev-parse", "HEAD", in: family.parent.path) == parentHead)
        #expect(try await disk.git("stash", "list", in: family.repo).isEmpty)
        #expect(disk.exists(family.parent.path.appending(path: "wip.txt")))
        #expect(disk.exists(family.child.path))
    }

    @Test("Changes the parent got after the dialog opened refuse the merge too")
    func parentDirtiedMeanwhile() async throws {
        let family = try await family(task: nil, createdBy: .agent)
        let disk = family.disk
        let review = family.review
        let parentHead = try await disk.git("rev-parse", "HEAD", in: family.parent.path)
        await review.finish.beginMerge(family.child)
        #expect(try mergeDialog(review).refusal == nil)
        try disk.write("parent.txt", "edited\n", in: family.parent.path)

        await review.finish.runMerge(.squash, deleteAfter: false)
        #expect(try mergeDialog(review).refusal == .parentHasUncommittedChanges)
        #expect(try await disk.git("rev-parse", "HEAD", in: family.parent.path) == parentHead)
        #expect(try await disk.git("stash", "list", in: family.repo).isEmpty)
        #expect(try await disk.git("diff", "--name-only", in: family.parent.path) == "parent.txt")
    }

    @Test("A parent switched to another branch after the dialog opened gets nothing merged")
    func parentSwitchedMeanwhile() async throws {
        let family = try await family(task: nil, createdBy: .agent)
        let disk = family.disk
        let review = family.review
        let parentHead = try await disk.git("rev-parse", "HEAD", in: family.parent.path)
        await review.finish.beginMerge(family.child)
        #expect(try mergeDialog(review).refusal == nil)
        try await disk.git("switch", "--quiet", "-c", "experiment", in: family.parent.path)

        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(review.dialog == nil)
        guard case .failure(let title, _) = review.notice else {
            Issue.record("expected a failure notice, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "Nothing merged")
        #expect(try await disk.git("rev-parse", "HEAD", in: family.parent.path) == parentHead)
        #expect(try await disk.git("rev-parse", "feature/parent", in: family.repo) == parentHead)
    }

    @Test("Created by names the parent's folder, also once the parent is gone; a person's workspace has none")
    func creatorName() async throws {
        let family = try await family(task: "Build it", createdBy: .agent)
        let project = family.project
        #expect(project.workspaceTree.map(\.workspace.path) == [family.parent.path, family.child.path])
        #expect(project.workspaceTree.map(\.depth) == [0, 1])
        #expect(project.creatorName(of: family.child) == family.parent.folderName)
        #expect(project.creatorName(of: family.parent) == nil)

        try await family.disk.git(
            "worktree",
            "remove",
            "--force",
            family.parent.path.path(percentEncoded: false),
            in: family.repo
        )
        await project.refreshGit()
        #expect(project.parentWorkspace(of: family.child) == nil)
        #expect(project.creatorName(of: family.child) == family.parent.folderName)
    }

    @Test("Without its parent the child merges into main, titled with the first commit it brings, the parent's")
    func missingParent() async throws {
        let family = try await family(task: "Build it", createdBy: .agent)
        let disk = family.disk
        let review = family.review
        try await disk.git(
            "worktree",
            "remove",
            "--force",
            family.parent.path.path(percentEncoded: false),
            in: family.repo
        )
        await family.project.refreshGit()
        let target = review.mergeTarget(of: family.child)
        #expect(!target.isParent)
        #expect(target.branch == "main")

        await review.finish.beginMerge(family.child)
        let facts = try mergeDialog(review)
        #expect(facts.target == "main")
        #expect(facts.commits.count == 2)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(try await disk.git("log", "-1", "--format=%s", in: family.repo) == "Merge feature/child: parent work")
    }

    @Test("An ordinary workspace still merges into main, its changes in main put aside and back")
    func ordinaryWorkspace() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "fix", name: "crash")
        try disk.write("fix.txt", "f\n", in: workspace.path)
        try await disk.commitAll("fix it", in: workspace.path)
        try disk.write("local.txt", "mine\n", in: repo)
        await project.refreshGit()
        let review = disk.center.store(for: project)
        let target = review.mergeTarget(of: workspace)
        #expect(target.branch == "main" && !target.isParent && target.name == "main")

        await review.finish.beginMerge(workspace)
        let facts = try mergeDialog(review)
        #expect(facts.refusal == nil)
        #expect(facts.uncommittedInTarget == 1)
        #expect(review.mergeMessage == "Merge fix/crash: fix it")
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(try await disk.git("log", "-1", "--format=%B", in: repo) == "Merge fix/crash: fix it")
        #expect(disk.exists(repo.appending(path: "local.txt")))
    }

    @Test("The prefilled message names the branch's first commit, not a later fix")
    func messageOfFirstCommit() async throws {
        let family = try await family(task: nil, createdBy: .user)
        try family.disk.write("child.txt", "c\nwrapped\n", in: family.child.path)
        try await family.disk.commitAll("Long lines wrap", in: family.child.path)
        await family.project.refreshGit()
        await family.review.finish.beginMerge(family.child)
        #expect(try mergeDialog(family.review).commits.map(\.subject) == ["Long lines wrap", "child work"])
        #expect(family.review.mergeMessage == "Merge feature/child: child work")
    }

    @Test("A squash into the parent ends with the task; the child then goes with its branch")
    func squashWithTask() async throws {
        let family = try await family(task: "Build the login form", createdBy: .user)
        let disk = family.disk
        let review = family.review
        await review.finish.beginMerge(family.child)
        await review.finish.runMerge(.squash, deleteAfter: true)
        let body = try await disk.git("log", "-1", "--format=%B", in: family.parent.path)
        #expect(body == "child work\n\nTask: Build the login form")
        #expect(!disk.exists(family.child.path))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.git("branch", "--list", "feature/child", in: family.repo).isEmpty)
    }

    @Test("A merge commit into the parent deletes the child and its branch after the merge")
    func mergeCommitDeletes() async throws {
        let family = try await family(task: nil, createdBy: .agent)
        let disk = family.disk
        let review = family.review
        await review.finish.beginMerge(family.child)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(!disk.exists(family.child.path))
        #expect(disk.exists(family.parent.path))
        guard case .merged(_, let target, _, _, let deleted, _, _, _, _, _) = review.notice else {
            Issue.record("expected a merged notice, got \(String(describing: review.notice))")
            return
        }
        #expect(target == "parent")
        #expect(deleted)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.git("branch", "--list", "feature/child", in: family.repo).isEmpty)
        #expect(!(try await disk.git("branch", "--list", "feature/parent", in: family.repo)).isEmpty)
    }
}
