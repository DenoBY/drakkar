import DrakkarCore
import DrakkarModel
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

    @Test("Review opens the Review mode without a tab and lists tracked and untracked changes")
    func opensMode() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("daemon/conn.py")]
        repository.untracked = ["scratch.py", ".venv/bin/python"]
        let setup = try #require(await reviewed(repository))
        let project = setup.project
        let review = setup.review
        let workspace = setup.workspace
        #expect(project.mode == .review)
        #expect(project.tabs.allSatisfy { $0.content == .panes })
        #expect(review.files.map(\.path) == ["daemon/conn.py", "scratch.py"])
        #expect(review.files.last?.additions == 2)
        #expect(review.selection?.file.path == "daemon/conn.py")
        #expect(review.selection?.newFileLines == ["one", "two"])
        review.review(project.main)
        #expect(project.tabs.allSatisfy { $0.content == .panes })
        #expect(review.target === project.main)
        #expect(workspace.isMerged == false)
    }

    @Test("A requested file wins over the one the copy left selected, on the same and on another copy")
    func requestedFileWins() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        let setup = try #require(await reviewed(repository))
        let review = setup.review
        #expect(review.selection?.file.path == "a.py")
        review.review(setup.workspace, file: "b.py")
        _ = await eventually { review.selection?.file.path == "b.py" }
        #expect(review.selection?.file.path == "b.py")
        review.review(setup.project.main)
        _ = await eventually { !review.isLoading }
        review.review(setup.workspace, file: "a.py")
        _ = await eventually { !review.isLoading && review.selection?.file.path == "a.py" }
        #expect(review.selection?.file.path == "a.py")
    }

    @Test("A reload that ends while a picked file is still being read keeps that file")
    func reloadKeepsPick() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        let setup = try #require(await reviewed(repository))
        let review = setup.review
        let held = setup.harness.heldReads
        #expect(review.selection?.file.path == "a.py")
        held.hold("b.py")
        review.select("b.py")
        #expect(await eventually { held.waiting == 1 })
        review.reload()
        #expect(await eventually { !review.isLoading })
        held.release()
        #expect(await eventually { review.selection?.file.path == "b.py" })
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
        #expect(markdown.hasPrefix("# Review comments\n\n## a.py\n- **L2 (removed, old file)** `y`\n  Keep this"))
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

    @Test("A range note covers the new lines of its rows, shows under the last row and quotes the rows")
    func rangeNote() async throws {
        let setup = try #require(await reviewed())
        let review = setup.review
        let excerpt = DiffExcerpt(
            path: "a.py",
            rows: [
                .init(kind: .removed, text: "old", line: 2),
                .init(kind: .added, text: "new", line: 2),
                .init(kind: .added, text: "more", line: 3),
            ]
        )
        let block = excerpt.block(asDiff: true, newFileLines: nil)
        #expect(review.addRangeNote(excerpt, block: block, rowLine: 3, onRemovedLine: false, text: " ") == nil)
        let note = try #require(
            review.addRangeNote(excerpt, block: block, rowLine: 3, onRemovedLine: false, text: "Why both?")
        )
        #expect(note.note.line == 2)
        #expect(note.note.endLine == 3)
        #expect(note.rowLine == 3)
        let markdown = try #require(review.notesMarkdown)
        #expect(markdown.contains("- **L2-3**\n  ```diff\n  -old\n  +new\n  +more\n  ```\n  Why both?"))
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
        #expect(title == "claude is not running")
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
        #expect(
            review.notice
                == .merged(name: "fix", target: "main", commits: 2, files: 1, workspaceDeleted: false, stash: nil)
        )
    }

    // Regression: Merge took the branch as it was at the click, with commits the dialog never listed.
    @Test("Merge takes the tip the dialog listed; a commit or another main branch since merges nothing")
    func mergeTakesShownTip() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py")]
        repository.commits = [commit("1", "first")]
        let setup = try #require(await reviewed(repository))
        let review = setup.review
        let git = setup.harness.git
        await review.beginMerge(setup.workspace)
        await review.runMerge(.squash, deleteAfter: false)
        #expect(git.state.withLock { $0.merges.map(\.branch) } == ["head-fix"])

        await review.beginMerge(setup.workspace)
        git.state.withLock { $0.heads["fix"] = "agent-commit" }
        await review.runMerge(.mergeCommit, deleteAfter: false)
        #expect(git.state.withLock { $0.merges.count } == 1)
        #expect(review.dialog == nil)
        #expect(review.notice.flatMap(Self.title) == "Nothing merged")

        git.state.withLock { $0.heads["fix"] = nil }
        await review.beginMerge(setup.workspace)
        git.state.withLock { $0.branches["project"] = "release" }
        await review.runMerge(.mergeCommit, deleteAfter: false)
        #expect(git.state.withLock { $0.merges.count } == 1)
        #expect(review.notice.flatMap(Self.title) == "Nothing merged")
    }

    private static func title(_ notice: ReviewNotice) -> String? {
        if case .failure(let title, _) = notice { title } else { nil }
    }

    // Regression: Review read a copy again only when its line counts moved, so a new file or a commit went unseen.
    @Test("Every git read of a copy moves its revision, which Review reads the changes again on")
    func gitRevisionMoves() async throws {
        let setup = try #require(await reviewed())
        let workspace = setup.workspace.gitRevision
        let main = setup.project.main.gitRevision
        await setup.project.refreshGit()
        #expect(setup.workspace.gitRevision > workspace)
        #expect(setup.project.main.gitRevision > main)
    }

    @Test("Reading the changes again asks gh about the pull request again only once the branch on origin moved")
    func pullRequestLookupKept() async throws {
        var repository = ReviewRepository()
        repository.upstream = "origin/worktree-fix"
        let setup = try #require(await reviewed(repository))
        let git = setup.harness.git
        let review = setup.review
        _ = await eventually { git.state.withLock { $0.pullRequestLookups } == 1 }
        review.reload()
        _ = await eventually { !review.isLoading }
        review.reload()
        _ = await eventually { !review.isLoading }
        #expect(git.state.withLock { $0.pullRequestLookups } == 1)

        git.state.withLock { $0.heads["fix"] = "pushed-since" }
        review.reload()
        #expect(await eventually { git.state.withLock { $0.pullRequestLookups } == 2 })
    }

    // Regression: every untracked file was read whole before its size was checked.
    @Test("A large new file is listed without its lines and without being read")
    func largeUntrackedNotRead() async throws {
        var repository = ReviewRepository()
        repository.untracked = ["dump.sql", "notes.txt"]
        repository.fileSizes = ["dump.sql": ReviewStore.largestUntrackedFile + 1, "notes.txt": 9]
        let setup = try #require(await reviewed(repository))
        let reads = setup.harness.git.state.withLock { $0.fileReads }
        #expect(!reads.contains("dump.sql"))
        #expect(reads.contains("notes.txt"))
        let size = ReviewStore.largestUntrackedFile + 1
        #expect(setup.review.files.first { $0.path == "dump.sql" }?.unreadable == .tooLarge(bytes: size))
    }

    @Test("A new file says why it has no lines: its size when too large, nothing when not UTF-8, bin when binary")
    func unreadableUntrackedFiles() async throws {
        var repository = ReviewRepository()
        repository.untracked = ["dump.sql", "legacy.csv", "logo.png", "notes.md"]
        repository.fileSizes = ["dump.sql": 3_100_000]
        repository.fileBytes = [
            "legacy.csv": Data([0x49, 0xCC, 0xE0, 0x0A]),
            "logo.png": Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]),
        ]
        let setup = try #require(await reviewed(repository))
        let files = Dictionary(uniqueKeysWithValues: setup.review.files.map { ($0.path, $0) })
        #expect(files["dump.sql"]?.unreadable == .tooLarge(bytes: 3_100_000))
        #expect(files["dump.sql"]?.countsStandIn == "3.1 MB")
        #expect(files["legacy.csv"]?.unreadable == .notUTF8)
        #expect(files["legacy.csv"]?.countsStandIn == "")
        #expect(files["logo.png"]?.unreadable == .binary)
        #expect(files["logo.png"]?.countsStandIn == "bin")
        #expect(files["notes.md"]?.unreadable == nil)
        #expect(files["notes.md"]?.countsStandIn == nil)
        #expect(files["notes.md"]?.additions == 2)
    }

    // Regression: notes and choices kept by path went to the next ws-N made at the same path.
    @Test("A copy that only left git's list keeps its notes; a workspace made at its path starts without them")
    func goneWorkspaceForgotten() async throws {
        let setup = try #require(await reviewed())
        let review = setup.review
        let git = setup.harness.git
        review.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "", text: "Why?")
        review.compare(.uncommitted)
        #expect(!review.notes(of: setup.workspace).isEmpty)
        #expect(review.comparisons[ReviewStore.key(setup.workspace)] == .uncommitted)

        git.state.withLock { $0.workspaces = [] }
        await setup.project.refreshGit()
        git.state.withLock { $0.workspaces = ["fix"] }
        await setup.project.refreshGit()
        let again = try #require(setup.project.workspaces.first { $0.folderName == "fix" })
        #expect(!review.notes(of: again).isEmpty)

        setup.project.forgetEarlierWorkspace(at: again.path)
        #expect(review.notes(of: again).isEmpty)
        #expect(review.comparisons[ReviewStore.key(again)] == nil)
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

    @Test("Delete keeps the workspace's claude with its last screen, removes it with its branch and reviews main")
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
        await review.runDeleteWithOwnWork()
        let removed = harness.git.state.withLock { $0.removed }
        #expect(removed.map(\.branch) == [.ifMerged])
        #expect(project.workspaces.isEmpty)
        #expect(project.tabs(for: workspace).isEmpty)
        let tab = try #require(project.tabs.first { $0.workspacePath == workspace.path })
        #expect(tab.retirement?.title == "\(workspace.name) deleted")
        #expect(tab.agentPane?.statusWord == "deleted")
        #expect(review.target === project.main)
    }

    @Test("Push sends the branch under its own name and sets the upstream")
    func push() async throws {
        let setup = try #require(await reviewed())
        let harness = setup.harness
        let review = setup.review
        let workspace = setup.workspace
        await review.push(workspace)
        let pushes = harness.git.state.withLock { $0.pushes }
        #expect(pushes == [PushRequest(branch: "worktree-fix", remoteBranch: "worktree-fix", setUpstream: true)])
        #expect(
            review.notice
                == .pushed(
                    remoteBranch: "worktree-fix",
                    localBranch: "worktree-fix",
                    workspace: workspace.path
                )
        )
    }

    @Test("Create PR offers branches but workspace ones and their upstreams, pushes, then opens it")
    func pullRequest() async throws {
        var repository = ReviewRepository()
        repository.workspaces = ["fix", "other"]
        repository.refs = [
            BranchRef(name: "main", fullName: "refs/heads/main", kind: .local, target: "1"),
            BranchRef(name: "dev", fullName: "refs/heads/dev", kind: .local, target: "2"),
            BranchRef(name: "worktree-fix", fullName: "refs/heads/worktree-fix", kind: .local, target: "3"),
            BranchRef(
                name: "worktree-other",
                fullName: "refs/heads/worktree-other",
                kind: .local,
                target: "5",
                upstream: "origin/other-pushed"
            ),
            BranchRef(name: "origin/HEAD", fullName: "refs/remotes/origin/HEAD", kind: .remote, target: "1"),
            BranchRef(name: "origin/main", fullName: "refs/remotes/origin/main", kind: .remote, target: "1"),
            BranchRef(
                name: "origin/other-pushed",
                fullName: "refs/remotes/origin/other-pushed",
                kind: .remote,
                target: "5"
            ),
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
        #expect(facts.bases.map(\.name) == ["main", "dev", "origin/main", "origin/worktree-x"])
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

    // MARK: - Nothing lost behind the user's back

    /// What a merge with "Delete workspace after merge" left behind.
    private struct MergeResult {
        let removed: [BranchChoice]
        let notice: ReviewNotice?
        let workspaces: Int
    }

    private func mergeAndDelete(_ way: MergeWay, _ change: (inout ReviewRepository) -> Void) async throws
        -> MergeResult
    {
        var repository = ReviewRepository()
        repository.commits = [commit("1", "first")]
        repository.commitsAfterMerge = way == .squash ? repository.commits : []
        // A squash leaves the branch's own commits out of main, which `branch -d` checks.
        if way == .squash { repository.aheadByCopy["project"] = repository.commits.count }
        change(&repository)
        let setup = try #require(await reviewed(repository))
        await setup.review.beginMerge(setup.workspace)
        await setup.review.runMerge(way, deleteAfter: true)
        let removed = setup.harness.git.state.withLock { $0.removed.map(\.branch) }
        return MergeResult(removed: removed, notice: setup.review.notice, workspaces: setup.project.workspaces.count)
    }

    @Test("Delete after a merge commit or a rebase deletes the branch only when it is merged")
    func deleteAfterMerge() async throws {
        for way in [MergeWay.mergeCommit, .rebase] {
            let result = try await mergeAndDelete(way) { _ in }
            #expect(result.removed == [.ifMerged])
            #expect(result.workspaces == 0)
        }
    }

    @Test("Delete after a squash deletes the branch at the squashed tip, and keeps it when the tip moved")
    func deleteAfterSquash() async throws {
        let kept = try await mergeAndDelete(.squash) { _ in }
        #expect(kept.removed == [.force])
        let moved = try await mergeAndDelete(.squash) { $0.headsDuringMerge = ["fix": "new-commit"] }
        #expect(moved.removed.isEmpty)
        #expect(moved.workspaces == 1)
        guard case .failure(let title, _) = moved.notice else {
            Issue.record("expected a notice that the workspace was kept")
            return
        }
        #expect(title == "Merged; fix kept")
    }

    @Test("Delete after a merge keeps a workspace that got new uncommitted files during the merge")
    func deleteAfterMergeWithNewFiles() async throws {
        let result = try await mergeAndDelete(.mergeCommit) { $0.untrackedDuringMerge = ["new.py"] }
        #expect(result.removed.isEmpty)
        #expect(result.workspaces == 1)
        guard case .failure(_, let detail) = result.notice else {
            Issue.record("expected a notice that the workspace was kept")
            return
        }
        #expect(detail.contains("new.py"))
    }

    @Test("Delete after a merge keeps a workspace whose files appear between the last check and the removal read")
    func deleteAfterMergeWithLateFiles() async throws {
        let result = try await mergeAndDelete(.mergeCommit) { $0.untrackedOnRemovalRead = ["late.py"] }
        #expect(result.removed.isEmpty)
        #expect(result.workspaces == 1)
        guard case .failure(let title, let detail) = result.notice else {
            Issue.record("expected a notice that the workspace was kept")
            return
        }
        #expect(title == "Merged; fix kept")
        #expect(detail.contains("late.py"))
    }

    @Test("Delete does nothing when the workspace changed after the dialog listed what is lost")
    func deleteChangedWorkspace() async throws {
        let setup = try #require(await reviewed())
        await setup.review.beginDelete(setup.workspace)
        setup.harness.git.state.withLock { $0.untracked = ["later.py"] }
        await setup.review.runDeleteWithOwnWork()
        #expect(setup.harness.git.state.withLock { $0.removed.isEmpty })
        #expect(setup.project.workspaces.count == 1)
    }

    @Test("Notes are not sent to an exited claude and stay")
    func sendToExitedAgent() async throws {
        let setup = try #require(await reviewed())
        setup.project.open(setup.workspace)
        let tab = try #require(setup.project.tab(for: setup.workspace))
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        setup.project.paneExited(pane, code: 1)
        setup.review.review(setup.workspace)
        setup.review.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "", text: "Note")
        setup.review.sendNotes()
        #expect(setup.review.notes.count == 1)
        #expect(setup.harness.sent.items.withLock { $0.isEmpty })
        guard case .failure(let title, _) = setup.review.notice else {
            Issue.record("expected a notice")
            return
        }
        #expect(title == "claude is not running")
    }

    @Test("Notes go to a running claude as one message and are cleared")
    func sendToRunningAgent() async throws {
        let setup = try #require(await reviewed())
        setup.project.open(setup.workspace)
        let pane = try #require(setup.project.tab(for: setup.workspace)?.agentPane)
        #expect(await eventually { pane.command != nil })
        setup.review.review(setup.workspace)
        setup.review.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "x", text: "Note")
        setup.review.sendNotes()
        #expect(setup.review.notes.isEmpty)
        #expect(setup.harness.sent.items.withLock { $0.first?.hasPrefix("# Review comments") == true })
    }

    @Test("A first push under a name origin already has is refused and opens Create PR to rename it")
    func pushTakenName() async throws {
        var repository = ReviewRepository()
        repository.remoteBranches = ["worktree-fix"]
        let setup = try #require(await reviewed(repository))
        await setup.review.push(setup.workspace)
        #expect(setup.harness.git.state.withLock { $0.pushes.isEmpty })
        guard case .pullRequest(let facts) = setup.review.dialog else {
            Issue.record("expected the pull request dialog")
            return
        }
        #expect(facts.remoteBranch == "worktree-fix")
        await setup.review.createPullRequest(
            remoteBranch: "worktree-fix",
            title: "T",
            body: "",
            base: "main",
            isDraft: false
        )
        #expect(setup.harness.git.state.withLock { $0.pushes.isEmpty })
        await setup.review.createPullRequest(remoteBranch: "fix-2", title: "T", body: "", base: "main", isDraft: false)
        #expect(setup.harness.git.state.withLock { $0.pushes.map(\.remoteBranch) } == ["fix-2"])
    }
}
