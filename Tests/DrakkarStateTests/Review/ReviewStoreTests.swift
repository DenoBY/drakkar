import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review store")
struct ReviewStoreTests {
    /// A project on the fakes with `copy` open in Review.
    private struct Reviewed {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
        let workspace: WorkspaceModel
    }

    private func reviewed(_ repository: ReviewRepository = ReviewRepository(), copy: String = "fix") async -> Reviewed?
    {
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let found = copy == "main" ? project.main : project.workspaces.first { $0.folderName == copy }
        guard let workspace = found else { return nil }
        review.review(workspace)
        _ = await eventually { !review.isLoading && (review.selection != nil || review.files.isEmpty) }
        return Reviewed(harness: harness, project: project, review: review, workspace: workspace)
    }

    @Test("Review opens one tab named after the copy and lists tracked and untracked changes")
    func opensTab() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("daemon/conn.py")]
        repository.untracked = ["scratch.py", ".venv/bin/python"]
        let setup = try #require(await reviewed(repository))
        let project = setup.project
        let review = setup.review
        let workspace = setup.workspace
        let tabs = project.tabs.filter { $0.content != .panes }
        #expect(tabs.count == 1)
        #expect(tabs.first.map(project.title(of:)) == "Review · fix")
        #expect(review.files.map(\.path) == ["daemon/conn.py", "scratch.py"])
        #expect(review.files.last?.additions == 2)
        #expect(review.selection?.file.path == "daemon/conn.py")
        #expect(review.selection?.newFileLines == ["one", "two"])
        review.review(project.main)
        #expect(project.tabs.filter { $0.content != .panes }.map(project.title(of:)) == ["Review · main"])
        #expect(review.target === project.main)
        #expect(workspace.isMerged == false)
    }

    @Test("Notes are kept per copy, edited, removed and rendered as one markdown message")
    func notes() async throws {
        let setup = try #require(await reviewed())
        let project = setup.project
        let review = setup.review
        let workspace = setup.workspace
        review.addNote(path: "b.py", line: 4, onRemovedLine: false, code: "x = 1", text: "Why?")
        let removed = review.addNote(path: "a.py", line: 2, onRemovedLine: true, code: "y", text: "  Keep this  ")
        #expect(review.addNote(path: "a.py", line: 3, onRemovedLine: false, code: "", text: "   ") == nil)
        #expect(review.notes.count == 2)
        #expect(review.notes(inFile: "a.py").first?.note.text == "Keep this")
        let markdown = try #require(review.notesMarkdown)
        #expect(markdown.hasPrefix("# Review comments\n\n## a.py\n- **L2** `y`\n  Keep this"))
        if let removed { review.updateNote(removed.id, text: "Keep it") }
        #expect(review.notes(inFile: "a.py").first?.note.text == "Keep it")
        review.review(project.main)
        #expect(review.notes.isEmpty)
        review.review(workspace)
        #expect(review.notes(of: workspace).count == 2)
        if let removed { review.updateNote(removed.id, text: "") }
        #expect(review.notes.count == 1)
        review.clearNotes()
        #expect(review.notes.isEmpty)
    }

    @Test("Send to claude without a running agent keeps the notes and says why")
    func sendWithoutAgent() async throws {
        let setup = try #require(await reviewed())
        let harness = setup.harness
        let review = setup.review
        review.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "", text: "Note")
        review.sendNotes()
        #expect(review.notes.count == 1)
        #expect(harness.sent.items.withLock { $0.isEmpty })
        guard case .failure(let title, _) = review.notice else {
            Issue.record("expected a failure notice")
            return
        }
        #expect(title == "Notes not sent")
    }

    @Test("Merge shows the commits, merges the branch and marks the workspace merged")
    func merge() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py")]
        repository.commits = [commit("2", "second"), commit("1", "first")]
        let setup = try #require(await reviewed(repository))
        let harness = setup.harness
        let project = setup.project
        let review = setup.review
        let workspace = setup.workspace
        await review.beginMerge(workspace)
        guard case .merge(let facts) = review.dialog else {
            Issue.record("expected the merge dialog")
            return
        }
        #expect(facts.branch == "worktree-fix")
        #expect(facts.target == "main")
        #expect(facts.commits.count == 2)
        #expect(facts.fileCount == 1)
        await review.runMerge(.rebase, deleteAfter: false)
        #expect(review.dialogGeneration > 0 && { if case .none = review.dialog { true } else { false } }())
        #expect(workspace.isMerged)
        #expect(project.note(for: workspace).hasSuffix("merged") || project.tab(for: workspace) == nil)
        let merges = harness.git.state.withLock { $0.merges }
        #expect(merges.map(\.branch) == ["worktree-fix"])
        guard case .rebase(let folder) = merges.first?.strategy else {
            Issue.record("expected a rebase in the workspace folder")
            return
        }
        #expect(folder == workspace.path)
        #expect(review.notice == .merged(name: "fix", commits: 2, files: 1, workspaceDeleted: false, stash: nil))
    }

    @Test("A merge that would conflict changes nothing and opens the conflict dialog with counts")
    func conflict() async throws {
        var repository = ReviewRepository()
        repository.mergeOutcome = .conflicted(paths: ["a.py"], withUncommittedChanges: false)
        let setup = try #require(await reviewed(repository))
        let harness = setup.harness
        let project = setup.project
        let review = setup.review
        let workspace = setup.workspace
        // The review holds its project weakly; the harness keeps the app alive.
        defer { withExtendedLifetime((harness, project)) {} }
        await review.beginMerge(workspace)
        await review.runMerge(.mergeCommit, deleteAfter: false)
        guard case .conflict(let facts) = review.dialog else {
            Issue.record("expected the conflict dialog")
            return
        }
        #expect(facts.files == [ConflictFile(path: "a.py", conflicts: 1)])
        #expect(!facts.withUncommittedChanges)
        #expect(!workspace.isMerged)
    }

    @Test("The merged state goes away once the branch moves on")
    func mergedUntilMoved() async throws {
        let setup = try #require(await reviewed())
        let harness = setup.harness
        let project = setup.project
        let review = setup.review
        let workspace = setup.workspace
        await review.beginMerge(workspace)
        await review.runMerge(.mergeCommit, deleteAfter: false)
        #expect(workspace.isMerged)
        harness.git.state.withLock { $0.heads["fix"] = "new-commit" }
        await project.refreshGit()
        #expect(!workspace.isMerged)
    }

    @Test("Delete closes the workspace's tabs, removes it with its branch and reviews main")
    func delete() async throws {
        let setup = try #require(await reviewed())
        let harness = setup.harness
        let project = setup.project
        let review = setup.review
        let workspace = setup.workspace
        project.open(workspace)
        review.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "", text: "Note")
        await review.beginDelete(workspace)
        guard case .delete(let facts) = review.dialog else {
            Issue.record("expected the delete dialog")
            return
        }
        #expect(facts.folder == ".worktrees/fix")
        #expect(facts.branch == "worktree-fix")
        #expect(facts.unsentNotes == 1)
        #expect(facts.agent == .claude)
        await review.runDelete(keepBranch: false)
        let removed = harness.git.state.withLock { $0.removed }
        #expect(removed.map(\.branch) == [.force])
        #expect(project.workspaces.isEmpty)
        #expect(!project.tabs.contains { $0.workspacePath == workspace.path })
        #expect(review.target === project.main)
    }

    @Test("Discard throws away only the picked files of the main checkout")
    func discard() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        let setup = try #require(await reviewed(repository, copy: "main"))
        let harness = setup.harness
        let review = setup.review
        await review.beginDiscard()
        guard case .discard(let facts) = review.dialog else {
            Issue.record("expected the discard dialog")
            return
        }
        #expect(facts.files.map(\.path) == ["a.py", "b.py"])
        #expect(facts.head == "head-pr".replacingOccurrences(of: "pr", with: "project").prefix(7).description)
        await review.runDiscard(["b.py"])
        #expect(harness.git.state.withLock { $0.discarded } == ["b.py"])
    }

    @Test("Push sends the branch under its session-title name and sets the upstream")
    func push() async throws {
        let setup = try #require(await reviewed())
        let harness = setup.harness
        let review = setup.review
        let workspace = setup.workspace
        await review.push(workspace)
        let pushes = harness.git.state.withLock { $0.pushes }
        #expect(pushes == [PushRequest(branch: "worktree-fix", remoteBranch: "fix", setUpstream: true)])
        #expect(review.notice == .pushed(remoteBranch: "fix", localBranch: "worktree-fix", workspace: workspace.path))
    }

    @Test("Create PR offers local and origin branches without workspace branches, pushes, then opens it")
    func pullRequest() async throws {
        var repository = ReviewRepository()
        repository.refs = [
            BranchRef(name: "main", fullName: "refs/heads/main", kind: .local, target: "1"),
            BranchRef(name: "dev", fullName: "refs/heads/dev", kind: .local, target: "2"),
            BranchRef(name: "worktree-fix", fullName: "refs/heads/worktree-fix", kind: .local, target: "3"),
            BranchRef(name: "origin/HEAD", fullName: "refs/remotes/origin/HEAD", kind: .remote, target: "1"),
            BranchRef(name: "origin/main", fullName: "refs/remotes/origin/main", kind: .remote, target: "1"),
            BranchRef(
                name: "origin/worktree-x",
                fullName: "refs/remotes/origin/worktree-x",
                kind: .remote,
                target: "4"
            ),
        ]
        let setup = try #require(await reviewed(repository))
        let harness = setup.harness
        let review = setup.review
        let workspace = setup.workspace
        await review.beginPullRequest(workspace)
        guard case .pullRequest(let facts) = review.dialog else {
            Issue.record("expected the pull request dialog")
            return
        }
        #expect(facts.bases.map(\.name) == ["main", "dev", "origin/main"])
        #expect(facts.bases.first?.isDefault == true)
        #expect(facts.repository == "github.com/o/r")
        #expect(review.github == .ready)
        await review.createPullRequest(
            remoteBranch: "fix-it",
            title: "Fix it",
            body: "- fix",
            base: "origin/main",
            isDraft: true
        )
        #expect(harness.git.state.withLock { $0.pushes.map(\.remoteBranch) } == ["fix-it"])
        #expect(review.openPullRequest(of: workspace)?.number == 7)
        #expect(review.openPullRequest(of: workspace)?.state == .draft)
        guard case .pullRequestOpened(let number, _, let head, let base, let isDraft) = review.notice else {
            Issue.record("expected the pull request notice")
            return
        }
        #expect(number == 7)
        #expect(head == "fix-it")
        #expect(base == "main")
        #expect(isDraft)
    }
}
