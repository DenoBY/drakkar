import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("CLIGitClient merge or rebase in progress", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitOperationTests {
    let git = TempRepository.client

    /// `main` and `topic` both change `a.txt` and `b.txt`; `topic` also adds `c.txt`.
    private func forked() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try repo.write("b.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "topic")
        try repo.write("a.txt", "topic\n")
        try repo.write("b.txt", "topic\n")
        try repo.write("c.txt", "topic\n")
        try await repo.commitAll("topic")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("a.txt", "main\n")
        try repo.write("b.txt", "main\n")
        try await repo.commitAll("main")
        return repo
    }

    /// Five commits on `feature` replayed onto `main`; the second and the fourth conflict.
    private func rebasing() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try repo.write("b.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "feature")
        try repo.write("one.txt", "1\n")
        try await repo.commitAll("one")
        try repo.write("a.txt", "feature\n")
        try await repo.commitAll("two")
        try repo.write("three.txt", "3\n")
        try await repo.commitAll("three")
        try repo.write("b.txt", "feature\n")
        try await repo.commitAll("four")
        try repo.write("five.txt", "5\n")
        try await repo.commitAll("five")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("a.txt", "main\n")
        try repo.write("b.txt", "main\n")
        try await repo.commitAll("main")
        try await repo.git("switch", "--quiet", "feature")
        await #expect(throws: GitError.self) { try await repo.git("rebase", "--quiet", "main") }
        return repo
    }

    @Test("Nothing in progress reads as nil")
    func nothingInProgress() async throws {
        let repo = try await forked()
        #expect(try await git.operationInProgress(in: repo.url) == nil)
    }

    @Test("A stopped merge names the branch, what comes in and the files that still hold markers")
    func stoppedMerge() async throws {
        let repo = try await forked()
        await #expect(throws: GitError.self) { try await repo.git("merge", "--quiet", "topic") }

        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.kind == .merge)
        #expect(operation.branch == "main")
        #expect(operation.incoming == "topic")
        #expect(operation.unmergedPaths == ["a.txt", "b.txt"])
        #expect(operation.conflictedPaths == ["a.txt", "b.txt"])

        try repo.write("a.txt", "resolved\n")
        let after = try #require(try await git.operationInProgress(in: repo.url))
        #expect(after.unmergedPaths == ["a.txt", "b.txt"])
        #expect(after.conflictedPaths == ["b.txt"])
    }

    @Test("Continue refuses while markers remain, then commits the merge with its own message")
    func continueMerge() async throws {
        let repo = try await forked()
        await #expect(throws: GitError.self) { try await repo.git("merge", "--quiet", "topic") }
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        let head = try await repo.git("rev-parse", "HEAD")

        try repo.write("a.txt", "resolved\n")
        await #expect(throws: GitError.unresolvedConflicts(paths: ["b.txt"])) {
            try await git.continueOperation(operation, in: repo.url)
        }
        #expect(try await repo.git("rev-parse", "HEAD") == head)
        #expect(try await git.status(in: repo.url).changes.contains(FileChange(path: "a.txt", kind: .conflicted)))

        try repo.write("b.txt", "resolved\n")
        try repo.write("unrelated.txt", "mine\n")
        #expect(try await git.continueOperation(operation, in: repo.url) == nil)
        #expect(try await repo.git("rev-list", "--parents", "-1", "HEAD").split(separator: " ").count == 3)
        #expect(try await repo.git("log", "-1", "--format=%s") == "Merge branch 'topic'")
        #expect(try await repo.git("show", "HEAD:a.txt") == "resolved")
        #expect(try await repo.git("show", "HEAD:c.txt") == "topic")
        // A file the merge did not stop on stays out of the merge commit.
        #expect(try await repo.git("status", "--porcelain") == "?? unrelated.txt")
        #expect(try await git.operationInProgress(in: repo.url) == nil)
    }

    @Test("Abort puts the branch back as before the merge")
    func abortMerge() async throws {
        let repo = try await forked()
        let head = try await repo.git("rev-parse", "HEAD")
        await #expect(throws: GitError.self) { try await repo.git("merge", "--quiet", "topic") }
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        try repo.write("a.txt", "resolved\n")

        try await git.abort(operation, in: repo.url)
        #expect(try await git.operationInProgress(in: repo.url) == nil)
        #expect(try await repo.git("rev-parse", "HEAD") == head)
        #expect(try await repo.git("status", "--porcelain").isEmpty)
        // Nothing left to abort: nothing happens.
        try await git.abort(operation, in: repo.url)
    }

    @Test("Abort and Continue refuse a stop other than the one the user looked at")
    func otherStopRefused() async throws {
        let repo = try await rebasing()
        let rebase = try #require(try await git.operationInProgress(in: repo.url))
        #expect(rebase.incomingCommit == (try await repo.git("rev-parse", "main")))
        #expect(rebase.headName == "refs/heads/feature")
        #expect(rebase.origHead == (try await repo.git("rev-parse", "feature")))

        var merge = rebase
        merge.kind = .merge
        var otherStart = rebase
        otherStart.origHead = "0000000000000000000000000000000000000000"
        var otherOnto = rebase
        otherOnto.incomingCommit = "0000000000000000000000000000000000000000"
        await #expect(throws: GitError.operationChanged(isMerge: true)) { try await git.abort(merge, in: repo.url) }
        for stale in [otherStart, otherOnto] {
            await #expect(throws: GitError.operationChanged(isMerge: false)) {
                try await git.abort(stale, in: repo.url)
            }
            await #expect(throws: GitError.operationChanged(isMerge: false)) {
                try await git.continueOperation(stale, in: repo.url)
            }
        }
        #expect(try await git.operationInProgress(in: repo.url) == rebase)
    }

    @Test("Abort counts tracked files edited since a rebase stopped, staged or not, beyond the resolutions")
    func changesSinceRebaseStop() async throws {
        let repo = try await rebasing()
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(try await git.changesSinceStop(operation, in: repo.url) == [])

        try repo.write("a.txt", "resolved\n")
        try repo.write("one.txt", "edited during the stop\n")
        try repo.write("new.txt", "untracked\n")
        #expect(try await git.changesSinceStop(operation, in: repo.url) == ["one.txt"])
        try repo.write("b.txt", "staged during the stop\n")
        try await repo.git("add", "b.txt")
        #expect(try await git.changesSinceStop(operation, in: repo.url) == ["b.txt", "one.txt"])

        try await git.abort(operation, in: repo.url)
        #expect(repo.read("one.txt") == "1\n")
    }

    @Test("A rebase's changes since the stop do not depend on when the stop was first read")
    func changesSinceRebaseStopFreshClient() async throws {
        let repo = try await rebasing()
        try repo.write("one.txt", "edited before Drakkar looked\n")
        // A client that never read the stop, as after a restart of Drakkar.
        let fresh = CLIGitClient(runner: TempRepository.runner)
        let operation = try #require(try await fresh.operationInProgress(in: repo.url))
        #expect(try await fresh.changesSinceStop(operation, in: repo.url) == ["one.txt"])
    }

    /// A branch to rebase and its two commits.
    private struct Replaying {
        let repo: TempRepository
        let replayed: String
        let next: String
    }

    /// `feature` changes `a.txt` and adds `x.txt` in one commit, then adds `y.txt`, over a `main` that adds
    /// `main.txt` and, when `conflicting`, changes `a.txt` too.
    private func replaying(conflicting: Bool) async throws -> Replaying {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "feature")
        try repo.write("a.txt", "feature\n")
        try repo.write("x.txt", "x\n")
        let replayed = try await repo.commitAll("a and x")
        try repo.write("y.txt", "y\n")
        let next = try await repo.commitAll("y")
        try await repo.git("switch", "--quiet", "main")
        if conflicting { try repo.write("a.txt", "main\n") }
        try repo.write("main.txt", "main\n")
        try await repo.commitAll("main")
        try await repo.git("switch", "--quiet", "feature")
        return Replaying(repo: repo, replayed: replayed, next: next)
    }

    /// Runs `rebase -i main` with `todo` as its todo list.
    private func rebase(_ repo: TempRepository, todo: String) async throws {
        let folder = repo.sibling("rebase")
        try repo.write("todo", todo, in: folder)
        let editor = "sequence.editor=cp '\(folder.appending(path: "todo").path(percentEncoded: false))'"
        try await repo.git("-c", editor, "rebase", "--quiet", "-i", "main")
    }

    @Test("Abort counts edits of the replayed commit's files made after a rebase stopped on its conflicts")
    func changesSinceConflictedRebaseStop() async throws {
        let branch = try await replaying(conflicting: true)
        let repo = branch.repo
        await #expect(throws: GitError.self) { try await repo.git("rebase", "--quiet", "main") }
        #expect(try await repo.git("rev-parse", "REBASE_HEAD") == branch.replayed)
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(await git.operationCache.snapshot(of: repo.url, key: operation.stopKey) != nil)
        // `x.txt` is staged by the stop itself.
        #expect(try await git.changesSinceStop(operation, in: repo.url) == [])

        try repo.write("x.txt", "edited after the stop\n")
        #expect(try await git.changesSinceStop(operation, in: repo.url) == ["x.txt"])
        try await repo.git("add", "x.txt")
        try repo.write("main.txt", "edited too\n")
        #expect(try await git.changesSinceStop(operation, in: repo.url) == ["main.txt", "x.txt"])
    }

    @Test("An edit stop without conflicts names its commit, and edits of its files after the stop count")
    func changesSinceEditStop() async throws {
        let branch = try await replaying(conflicting: false)
        let repo = branch.repo
        try await rebase(repo, todo: "edit \(branch.replayed)\npick \(branch.next)\n")
        #expect(try await repo.git("rev-parse", "REBASE_HEAD") == branch.replayed)
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.unmergedPaths.isEmpty)
        #expect(await git.operationCache.snapshot(of: repo.url, key: operation.stopKey) != nil)
        #expect(try await git.changesSinceStop(operation, in: repo.url) == [])

        try repo.write("x.txt", "edited after the stop\n")
        #expect(try await git.changesSinceStop(operation, in: repo.url) == ["x.txt"])
        try repo.write("main.txt", "edited too\n")
        #expect(try await git.changesSinceStop(operation, in: repo.url) == ["main.txt", "x.txt"])

        try await git.abort(operation, in: repo.url)
        #expect(repo.read("x.txt") == "x\n")
    }

    @Test("An amend at an edit stop counts its files beyond the stop's own, before Drakkar looked too")
    func changesSinceAmendAtEditStop() async throws {
        let branch = try await replaying(conflicting: false)
        let repo = branch.repo
        try await rebase(repo, todo: "edit \(branch.replayed)\npick \(branch.next)\n")
        try repo.write("other.txt", "new at the stop\n")
        try repo.write("main.txt", "changed at the stop\n")
        try await repo.git("add", "other.txt", "main.txt")
        try await repo.git("commit", "--quiet", "--amend", "--no-edit")
        // A client that never read the stop, as after a restart of Drakkar.
        let fresh = CLIGitClient(runner: TempRepository.runner)
        let operation = try #require(try await fresh.operationInProgress(in: repo.url))
        #expect(try await fresh.changesSinceStop(operation, in: repo.url) == ["main.txt", "other.txt"])

        // Taking the commit apart leaves its changes on disk: nothing beyond them is lost.
        try await repo.git("reset", "--quiet", "--soft", "HEAD~1")
        try await repo.git("restore", "--quiet", "--staged", "--worktree", "--source=HEAD", "--", "main.txt")
        try await repo.git("rm", "--quiet", "--force", "other.txt")
        #expect(try await fresh.changesSinceStop(operation, in: repo.url) == [])
    }

    @Test("An amend at an edit stop that changes the replayed commit's files counts them, before Drakkar looked too")
    func changesSinceAmendOfOwnFiles() async throws {
        let branch = try await replaying(conflicting: false)
        let repo = branch.repo
        try await rebase(repo, todo: "edit \(branch.replayed)\npick \(branch.next)\n")
        try repo.write("x.txt", "amended at the stop\n")
        try await repo.git("commit", "--quiet", "--all", "--amend", "--no-edit")
        let fresh = CLIGitClient(runner: TempRepository.runner)
        let operation = try #require(try await fresh.operationInProgress(in: repo.url))
        #expect(try await fresh.changesSinceStop(operation, in: repo.url) == ["x.txt"])
    }

    @Test("A pull that rebases and stops is read on its own: an earlier finished rebase is not its last step")
    func changesSincePullRebaseStop() async throws {
        let origin = try await TempRepository(bare: true)
        let repo = try await TempRepository()
        try repo.write("f.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("remote", "add", "origin", origin.url.path(percentEncoded: false))
        try await repo.git("push", "--quiet", "-u", "origin", "HEAD")
        let theirs = repo.sibling("theirs")
        let originPath = origin.url.path(percentEncoded: false)
        try await TempRepository.git(["clone", "--quiet", originPath, theirs.path()], in: repo.url)
        try repo.write("f.txt", "theirs\n", in: theirs)
        try await repo.commitAll("their f", in: theirs)
        try await repo.git("push", "--quiet", in: theirs)

        try await repo.git("-c", "sequence.editor=true", "rebase", "--quiet", "-i", "HEAD")
        try repo.write("g1.txt", "g1\n")
        try await repo.commitAll("g1")
        try repo.write("g2.txt", "g2\n")
        try await repo.commitAll("g2")
        try repo.write("f.txt", "mine\n")
        try await repo.commitAll("my f")
        await #expect(throws: GitError.self) { try await repo.git("-c", "pull.rebase=true", "pull", "--quiet") }
        let fresh = CLIGitClient(runner: TempRepository.runner)
        let operation = try #require(try await fresh.operationInProgress(in: repo.url))
        #expect(operation.unmergedPaths == ["f.txt"])
        #expect(try await fresh.changesSinceStop(operation, in: repo.url) == [])
    }

    @Test("Only moves of HEAD after the current rebase's last step name where that step left it")
    func headBeforeOwnCommits() {
        let rebaseOnly = "b2\0rebase (edit): y\0" + "a1\0rebase (start): checkout main\0"
        #expect(GitParser.headBeforeOwnCommits(rebaseOnly) == nil)
        let amended = "c3\0commit (amend): y amended\0" + rebaseOnly
        #expect(GitParser.headBeforeOwnCommits(amended) == "b2")
        #expect(GitParser.headBeforeOwnCommits("c3\0commit: x\0") == nil)
        #expect(GitParser.headBeforeOwnCommits("") == nil)
        let fastForward =
            "c3\0commit (amend): y\0" + "b2\0rebase: fast-forward\0" + "a1\0rebase (start): checkout main\0"
        #expect(GitParser.headBeforeOwnCommits(fastForward) == "b2")

        let earlier = "e5\0rebase (finish): returning to refs/heads/main\0" + "e4\0rebase (start): checkout HEAD~1\0"
        let pull = "p2\0pull -q (pick): g2\0" + "p1\0pull -q (start): checkout p0\0" + "c3\0commit: f\0"
        #expect(GitParser.headBeforeOwnCommits(pull + earlier) == nil)
        let committedInPull = "c4\0commit: resolved\0" + pull + earlier
        #expect(GitParser.headBeforeOwnCommits(committedInPull) == "p2")
        // A commit whose message reads like a start is no start.
        #expect(GitParser.headBeforeOwnCommits("c3\0commit: x (start): y\0" + earlier) == nil)
        #expect(GitParser.headBeforeOwnCommits("c3\0commit: x\0" + "b2\0rebase (finish): back\0") == nil)
    }

    @Test("A failed exec after an edit stop leaves no REBASE_HEAD: an edit before the first read counts")
    func changesSinceExecStop() async throws {
        let branch = try await replaying(conflicting: false)
        let repo = branch.repo
        try await rebase(repo, todo: "edit \(branch.replayed)\nexec false\npick \(branch.next)\n")
        await #expect(throws: GitError.self) { try await repo.git("rebase", "--continue") }
        // git deletes REBASE_HEAD before each step: a stop on no commit keeps none of an earlier one.
        await #expect(throws: GitError.self) { try await repo.git("rev-parse", "--verify", "--quiet", "REBASE_HEAD") }
        try repo.write("x.txt", "edited at the exec stop\n")
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.kind == .rebase(step: 2, total: 3))
        #expect(await git.operationCache.snapshot(of: repo.url, key: operation.stopKey) != nil)
        #expect(try await git.changesSinceStop(operation, in: repo.url) == ["x.txt"])
    }

    @Test("A merge's abort loses staged changes and later edits of its files, not unstaged edits of others")
    func changesSinceMergeStop() async throws {
        let repo = try await forked()
        try repo.write("untouched.txt", "base\n")
        try repo.write("staged.txt", "base\n")
        try await repo.commitAll("more files")
        await #expect(throws: GitError.self) { try await repo.git("merge", "--quiet", "topic") }
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        // The snapshot of the merge's files is taken in its own task; wait for it before editing.
        #expect(await git.operationCache.snapshot(of: repo.url, key: operation.stopKey) != nil)
        #expect(try await git.changesSinceStop(operation, in: repo.url) == [])

        try repo.write("untouched.txt", "unstaged edit, kept by merge --abort\n")
        try repo.write("staged.txt", "staged edit\n")
        try await repo.git("add", "staged.txt")
        try repo.write("c.txt", "edited after the merge brought it\n")
        #expect(try await git.changesSinceStop(operation, in: repo.url) == ["c.txt", "staged.txt"])

        // git refuses to abort over an unstaged edit of a merged file; put it back to see the rest kept.
        try await repo.git("checkout", "--", "c.txt")
        try await git.abort(operation, in: repo.url)
        #expect(repo.read("untouched.txt") == "unstaged edit, kept by merge --abort\n")
    }

    @Test("Cached state paths are dropped once the git directory is gone")
    func statePathsForgotten() throws {
        let cache = OperationCache()
        let repository = URL(filePath: "/tmp/drakkar-no-such-repo/", directoryHint: .isDirectory)
        cache.setStatePaths(
            ["/tmp/x/rebase-merge", "/tmp/x/rebase-apply", "/nonexistent-gitdir/MERGE_HEAD"],
            of: repository
        )
        #expect(cache.statePaths(of: repository) == nil)
        cache.setStatePaths(["/tmp/rebase-merge", "/tmp/rebase-apply", "/tmp/MERGE_HEAD"], of: repository)
        #expect(cache.statePaths(of: repository) != nil)
    }

    @Test("A stopped rebase names its branch, what it replays onto and the commit it stopped at")
    func stoppedRebase() async throws {
        let repo = try await rebasing()
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.kind == .rebase(step: 2, total: 5))
        #expect(operation.branch == "feature")
        #expect(operation.incoming == "main")
        #expect(operation.conflictedPaths == ["a.txt"])
    }

    @Test("Continue replays the rebase to its next stop, then to its end")
    func continueRebase() async throws {
        let repo = try await rebasing()
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        await #expect(throws: GitError.unresolvedConflicts(paths: ["a.txt"])) {
            try await git.continueOperation(operation, in: repo.url)
        }

        try repo.write("a.txt", "resolved\n")
        let next = try #require(try await git.continueOperation(operation, in: repo.url))
        #expect(next.kind == .rebase(step: 4, total: 5))
        #expect(next.conflictedPaths == ["b.txt"])

        try repo.write("b.txt", "resolved\n")
        #expect(try await git.continueOperation(next, in: repo.url) == nil)
        #expect(try await repo.git("rev-parse", "--abbrev-ref", "HEAD") == "feature")
        #expect(try await repo.git("rev-list", "--count", "main..feature") == "5")
        #expect(try await repo.git("show", "feature:a.txt") == "resolved")
    }

    @Test("Abort puts the branch back as before the rebase")
    func abortRebase() async throws {
        let repo = try await rebasing()
        let tip = try await repo.git("rev-parse", "feature")
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        try await git.abort(operation, in: repo.url)
        #expect(try await git.operationInProgress(in: repo.url) == nil)
        #expect(try await repo.git("rev-parse", "--abbrev-ref", "HEAD") == "feature")
        #expect(try await repo.git("rev-parse", "HEAD") == tip)
    }

    @Test("A stopped rebase names the commit it replays, which Skip leaves out on the way to the next stop")
    func skipRebase() async throws {
        let repo = try await rebasing()
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        let replayed = try #require(operation.replayed)
        #expect(replayed.hash == (try await repo.git("rev-parse", "feature~3")))
        #expect(replayed.subject == "two")
        try repo.write("a.txt", "half resolved\n")

        let next = try #require(try await git.skip(operation, in: repo.url))
        #expect(next.kind == .rebase(step: 4, total: 5))
        #expect(next.replayed?.subject == "four")
        #expect(next.conflictedPaths == ["b.txt"])
        #expect(repo.read("a.txt") == "main\n")

        #expect(try await git.skip(next, in: repo.url) == nil)
        #expect(try await repo.git("rev-parse", "--abbrev-ref", "HEAD") == "feature")
        #expect(try await repo.git("log", "--format=%s", "main..feature") == "five\nthree\none")
    }

    @Test("Skip refuses a merge, another replayed commit and a stop on an exec line")
    func skipRefused() async throws {
        let rebase = try await rebasing()
        let operation = try #require(try await git.operationInProgress(in: rebase.url))
        var other = operation
        other.replayed = ReplayedCommit(hash: "0000000000000000000000000000000000000000", subject: "x")
        await #expect(throws: GitError.operationChanged(isMerge: false)) { try await git.skip(other, in: rebase.url) }
        #expect(try await git.operationInProgress(in: rebase.url) == operation)

        let merging = try await forked()
        await #expect(throws: GitError.self) { try await merging.git("merge", "--quiet", "topic") }
        let merge = try #require(try await git.operationInProgress(in: merging.url))
        #expect(merge.replayed == nil)
        await #expect(throws: GitError.operationChanged(isMerge: true)) { try await git.skip(merge, in: merging.url) }

        let branch = try await replaying(conflicting: false)
        await #expect(throws: GitError.self) {
            try await self.rebase(branch.repo, todo: "exec false\npick \(branch.replayed)\n")
        }
        let exec = try #require(try await git.operationInProgress(in: branch.repo.url))
        #expect(exec.replayed == nil)
        await #expect(throws: GitError.operationChanged(isMerge: false)) {
            try await git.skip(exec, in: branch.repo.url)
        }
    }

    @Test("An edit stop has made its commit already: nothing to skip, Skip is refused and the commit stays")
    func skipRefusedAtEditStop() async throws {
        let branch = try await replaying(conflicting: false)
        let repo = branch.repo
        try await rebase(repo, todo: "edit \(branch.replayed)\npick \(branch.next)\n")
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.replayed?.hash == branch.replayed)
        #expect(operation.isCommitted)
        #expect(!operation.canSkip)
        await #expect(throws: GitError.operationChanged(isMerge: false)) { try await git.skip(operation, in: repo.url) }
        #expect(try await git.operationInProgress(in: repo.url) == operation)
        #expect(try await repo.git("log", "-1", "--format=%s") == "a and x")
    }

    @Test("Skip that leaves the commit out and stops at a failing exec line returns that stop")
    func skipStopsAtFailingExec() async throws {
        let branch = try await replaying(conflicting: true)
        let repo = branch.repo
        await #expect(throws: GitError.self) {
            try await self.rebase(repo, todo: "pick \(branch.replayed)\nexec false\npick \(branch.next)\n")
        }
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.canSkip)
        #expect(!operation.isCommitted)
        let next = try #require(try await git.skip(operation, in: repo.url))
        #expect(next.replayed == nil)
        #expect(next.unmergedPaths.isEmpty)
        #expect(try await repo.git("log", "-1", "--format=%s") == "main")
    }

    @Test("The sides of a conflicted file are read from the index stages")
    func conflictStages() async throws {
        let repo = try await forked()
        await #expect(throws: GitError.self) { try await repo.git("merge", "--quiet", "topic") }
        let read: (Int) async throws -> String? = { stage in
            try await git.fileContents("./a.txt", at: .stage(stage), in: repo.url).flatMap {
                String(bytes: $0, encoding: .utf8)
            }
        }
        #expect(try await read(1) == "base\n")
        #expect(try await read(2) == "main\n")
        #expect(try await read(3) == "topic\n")
        #expect(try await git.fileContents("c.txt", at: .stage(2), in: repo.url) == nil)
    }
}
