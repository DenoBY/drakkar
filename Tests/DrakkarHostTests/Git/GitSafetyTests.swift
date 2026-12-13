import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

@Suite("CLIGitClient safety", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitSafetyTests {
    let git = TempRepository.client

    /// A repository on `main` pushed to a bare remote, and a second clone of that remote that pushes too.
    ///
    /// Both live in the repository's temporary folder, so they go away with it.
    private func clones() async throws -> (mine: TempRepository, theirs: URL) {
        let mine = try await TempRepository()
        let remote = mine.sibling("remote.git")
        try await TempRepository.git(
            ["init", "--quiet", "--bare", "--initial-branch=main", remote.path()],
            in: mine.url
        )
        try mine.write("a.txt", "a\n")
        try await mine.commitAll("init")
        try await mine.git("remote", "add", "origin", remote.path())
        try await git.push(PushRequest(branch: "main", setUpstream: true), in: mine.url)
        let theirs = mine.sibling("theirs")
        try await TempRepository.git(["clone", "--quiet", remote.path(), theirs.path()], in: mine.url)
        return (mine, theirs)
    }

    /// Commits `content` into `path` in the other clone and pushes it to the remote's `main`.
    private func theyPush(_ path: String, _ content: String, mine: TempRepository, theirs: URL) async throws {
        try await mine.git("pull", "--quiet", "--ff-only", in: theirs)
        try mine.write(path, content, in: theirs)
        try await mine.commitAll("theirs", in: theirs)
        try await mine.git("push", "--quiet", "origin", "main", in: theirs)
    }

    // MARK: - Branches

    @Test("A branch or workspace started from origin/main gets no upstream")
    func noUpstreamFromRemoteBase() async throws {
        let (mine, _) = try await clones()
        // git's default; set so that no config on the Mac hides what it does.
        try await mine.git("config", "branch.autoSetupMerge", "true")
        try await git.createBranch("feature", at: "origin/main", checkout: true, in: mine.url)
        #expect(try await git.status(in: mine.url).branch == "feature")
        #expect(try await git.status(in: mine.url).upstream == nil)
        try await git.createBranch("later", at: "origin/main", checkout: false, in: mine.url)
        #expect(try await git.upstream(of: "later", in: mine.url) == nil)
        let worktree = mine.sibling("ws-1")
        try await git.addWorktree(at: worktree, newBranch: "ws-1", base: "origin/main", in: mine.url)
        #expect(try await git.status(in: worktree).upstream == nil)
    }

    @Test("A branch or workspace started from the remote branch of its own name tracks it")
    func upstreamFromSameName() async throws {
        let (mine, _) = try await clones()
        try await mine.git("push", "--quiet", "origin", "main:feature-x", "main:ws-2")
        try await git.fetch(in: mine.url)
        try await git.createBranch("feature-x", at: "origin/feature-x", checkout: true, in: mine.url)
        #expect(try await git.status(in: mine.url).upstream == "origin/feature-x")
        let worktree = mine.sibling("ws-2")
        try await git.addWorktree(at: worktree, newBranch: "ws-2", base: "origin/ws-2", in: mine.url)
        #expect(try await git.status(in: worktree).upstream == "origin/ws-2")
        // Only the whole `<remote>/<name>`: a deeper branch ending in the name is another branch.
        try await mine.git("push", "--quiet", "origin", "main:team/feature-y")
        try await git.fetch(in: mine.url)
        try await git.createBranch("feature-y", at: "origin/team/feature-y", checkout: false, in: mine.url)
        #expect(try await git.upstream(of: "feature-y", in: mine.url) == nil)
    }

    @Test("A base that reads as an option is a name git does not know: no workspace, no branch")
    func optionAsBase() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a\n")
        try await repo.commitAll("init")
        let worktree = repo.sibling("ws-1")
        await #expect(throws: GitError.self) {
            try await git.addWorktree(at: worktree, newBranch: "ws-1", base: "--no-checkout", in: repo.url)
        }
        #expect(!FileManager.default.fileExists(atPath: worktree.path(percentEncoded: false)))
        #expect(try await git.revision("refs/heads/ws-1", in: repo.url) == nil)
        #expect(try await git.revision("--no-checkout", in: repo.url) == nil)
    }

    // MARK: - Paths

    @Test("Paths are literal: a bracket in a file name is no pattern")
    func literalPaths() async throws {
        let repo = try await TempRepository()
        try repo.write("routes/[id].ts", "one\n")
        try repo.write("routes/d.ts", "one\n")
        try await repo.commitAll("init")
        try repo.write("routes/[id].ts", "two\n")
        try repo.write("routes/d.ts", "two\n")

        _ = try await git.commit(message: "id only", paths: ["routes/[id].ts"], amend: false, in: repo.url)
        #expect(try await repo.git("show", "--name-only", "--format=", "HEAD") == "routes/[id].ts")
        let diff = try await git.diff(.workingTree, paths: ["routes/[id].ts"], contextLines: 0, in: repo.url)
        #expect(diff.isEmpty)

        try repo.write("routes/[id].ts", "three\n")
        try await git.rollback(paths: ["routes/[id].ts"], to: "HEAD", deletingAdded: false, in: repo.url)
        #expect(repo.read("routes/[id].ts") == "two\n")
        #expect(repo.read("routes/d.ts") == "two\n")
        #expect(try await git.status(in: repo.url).changes.map(\.path) == ["routes/d.ts"])
        _ = try await git.commit(message: "d only", paths: ["routes/d.ts"], amend: false, in: repo.url)
        let log = try await git.log(LogQuery(scope: .head, paths: ["routes/[id].ts"]), in: repo.url)
        #expect(log.map(\.subject) == ["id only", "init"])
        #expect(try await git.log(LogQuery(scope: .head, paths: ["routes/"]), in: repo.url).count == 3)
    }

    @Test("The user's hooks still match patterns: literal paths are Drakkar's own")
    func hooksKeepPatterns() async throws {
        let repo = try await TempRepository()
        try repo.write("a.swift", "one\n")
        try await repo.commitAll("init")
        try repo.writeProgram(
            ".git/hooks/pre-commit",
            "#!/bin/sh\ngit diff --cached --name-only -- '*.swift' > .git/hooked\n"
        )
        try repo.write("a.swift", "two\n")
        _ = try await git.commit(message: "change", paths: ["a.swift"], amend: false, in: repo.url)
        #expect(repo.read(".git/hooked") == "a.swift\n")
    }

    // MARK: - Push

    @Test("A forced push refuses a remote commit that a fetch brought but the branch never took in")
    func forceNeedsWhatWasFetched() async throws {
        let (mine, theirs) = try await clones()
        try mine.write("a.txt", "mine\n")
        try await mine.commitAll("mine")
        try await git.push(PushRequest(branch: "main"), in: mine.url)
        try await theyPush("b.txt", "theirs\n", mine: mine, theirs: theirs)
        // A background fetch: the lease alone would now expect their commit and overwrite it.
        try await git.fetch(in: mine.url)
        try await mine.git("commit", "--quiet", "--amend", "-m", "mine, amended")

        await #expect(throws: GitError.pushRejected(.staleLease)) {
            try await git.push(PushRequest(branch: "main", forceWithLease: true), in: mine.url)
        }
        let remote = mine.sibling("remote.git")
        #expect(try await TempRepository.git(["log", "-1", "--format=%s", "main"], in: remote) == "theirs")

        _ = try await git.pull(.merge, from: nil, in: mine.url)
        try await git.push(PushRequest(branch: "main", forceWithLease: true), in: mine.url)
        #expect(try await TempRepository.git(["log", "--format=%s", "main"], in: remote).contains("theirs"))
    }

    // MARK: - Pull

    @Test("Pull reports changes that clash with what came in as kept in the stash")
    func pullKeepsClashInStash() async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("a.txt", "theirs\n", mine: mine, theirs: theirs)
        try mine.write("a.txt", "uncommitted\n")

        let restore = try await git.pull(.merge, from: nil, in: mine.url)
        let stash = try await mine.git("rev-parse", "refs/stash")
        #expect(restore == .keptInStash(commit: stash))
        #expect(try await mine.git("log", "-1", "--format=%s") == "theirs")
    }

    @Test("Pull puts changes back and says so; a clean copy has nothing to restore")
    func pullRestores() async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("b.txt", "theirs\n", mine: mine, theirs: theirs)
        #expect(try await git.pull(.merge, from: nil, in: mine.url) == .nothingToRestore)
        try await theyPush("c.txt", "theirs\n", mine: mine, theirs: theirs)
        try mine.write("a.txt", "uncommitted\n")
        #expect(try await git.pull(.rebase, from: nil, in: mine.url) == .restored)
        #expect(mine.read("a.txt") == "uncommitted\n")
    }

    @Test("A pull that stops on conflicts is undone and the changes put back", arguments: [PullMode.merge, .rebase])
    func stoppedPullIsUndone(mode: PullMode) async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("a.txt", "theirs\n", mine: mine, theirs: theirs)
        try mine.write("a.txt", "mine\n")
        let head = try await mine.commitAll("mine")
        try mine.write("other.txt", "untracked\n")
        try mine.write("a.txt", "mine, uncommitted\n")

        await #expect(throws: GitError.updateConflicted(paths: ["a.txt"])) {
            try await git.pull(mode, from: nil, in: mine.url)
        }
        #expect(try await mine.git("rev-parse", "HEAD") == head)
        #expect(try await git.isMerging(in: mine.url) == false)
        #expect(try await git.isRebasing(in: mine.url) == false)
        #expect(mine.read("a.txt") == "mine, uncommitted\n")
        #expect(mine.read("other.txt") == "untracked\n")
        #expect(try await mine.git("stash", "list").isEmpty)
    }

    @Test("A merge something else started while the pull ran is left alone")
    func othersMergeIsLeftAlone() async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("b.txt", "theirs\n", mine: mine, theirs: theirs)
        try await mine.git("switch", "--quiet", "-c", "topic")
        try mine.write("a.txt", "topic\n")
        let topic = try await mine.commitAll("topic")
        try await mine.git("switch", "--quiet", "main")
        try mine.write("a.txt", "main\n")
        try await mine.commitAll("main")
        // The pull fetches, then someone else's merge stops on its conflict and the pull fails.
        let client = CLIGitClient(
            runner: PullStandIn { request in
                let folder = try #require(request.currentDirectory)
                try await TempRepository.git(["fetch", "--quiet", "origin", "main"], in: folder)
                await #expect(throws: GitError.self) {
                    try await TempRepository.git(["merge", "--quiet", "topic"], in: folder)
                }
                return ProcessResult(status: 1)
            }
        )

        await #expect(throws: GitError.commandFailed(command: "pull", status: 1, message: "")) {
            try await client.pull(.merge, from: nil, in: mine.url)
        }
        #expect(try await mine.git("rev-parse", "MERGE_HEAD") == topic)
    }

    @Test("A stash entry someone else made while the pull ran is not taken for the autostash")
    func othersStashIsNoAutostash() async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("b.txt", "theirs\n", mine: mine, theirs: theirs)
        let client = CLIGitClient(
            runner: PullStandIn { request in
                let result = try await TempRepository.runner.run(request)
                let folder = try #require(request.currentDirectory)
                try Data("someone's\n".utf8).write(to: folder.appending(path: "a.txt"))
                try await TempRepository.git(["stash", "push", "--quiet", "-m", "someone"], in: folder)
                return result
            }
        )
        #expect(try await client.pull(.merge, from: nil, in: mine.url) == .nothingToRestore)
        #expect(try await mine.git("stash", "list", "--format=%gs") == "On main: someone")
    }

    @Test("Pull brings in a named remote branch when the branch has no upstream")
    func pullFromNamedBranch() async throws {
        let (mine, theirs) = try await clones()
        try await mine.git("branch", "--unset-upstream")
        try await theyPush("c.txt", "theirs\n", mine: mine, theirs: theirs)
        let source = UpstreamRef(remote: "origin", branch: "main")
        #expect(try await git.pull(.merge, from: source, in: mine.url) == .nothingToRestore)
        #expect(mine.read("c.txt") == "theirs\n")
    }

    // MARK: - Update onto the fetched upstream

    @Test("Update stashes nothing when the changed files are not ones the update changes, and keeps them")
    func updateLeavesChangesItDoesNotMeet() async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("b.txt", "theirs\n", mine: mine, theirs: theirs)
        try await git.fetch(in: mine.url)
        try mine.write("a.txt", "uncommitted\n")
        try mine.write("logs/access.log", "untracked\n")
        let spy = CommandSpy()
        let client = CLIGitClient(runner: spy)

        #expect(try await client.update(.merge, onto: "origin/main", in: mine.url) == .nothingToRestore)
        // An autostash put back cleanly leaves no entry: only the command says whether one was made.
        #expect(spy.arguments.contains { $0.contains("--no-autostash") })
        #expect(!spy.arguments.contains { $0.contains("--autostash") || $0.contains("stash") })
        #expect(try await mine.git("rev-parse", "HEAD") == mine.git("rev-parse", "origin/main"))
        #expect(mine.read("a.txt") == "uncommitted\n")
        #expect(mine.read("logs/access.log") == "untracked\n")
        #expect(try await mine.git("stash", "list").isEmpty)
    }

    @Test(
        "Update stashes changes the update meets and keeps a clash in the stash",
        arguments: [PullMode.merge, .rebase]
    )
    func updateKeepsClashInStash(mode: PullMode) async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("a.txt", "theirs\n", mine: mine, theirs: theirs)
        try await git.fetch(in: mine.url)
        try mine.write("a.txt", "uncommitted\n")

        let restore = try await git.update(mode, onto: "origin/main", in: mine.url)
        let stash = try await mine.git("rev-parse", "refs/stash")
        #expect(restore == .keptInStash(commit: stash))
        #expect(try await mine.git("log", "-1", "--format=%s") == "theirs")
    }

    @Test("A fast-forward moves a branch with no commits of its own; with some it refuses and changes nothing")
    func fastForwardOnly() async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("b.txt", "theirs\n", mine: mine, theirs: theirs)
        try await git.fetch(in: mine.url)
        try await mine.git("config", "merge.ff", "false")
        #expect(try await git.update(.fastForward, onto: "origin/main", in: mine.url) == .nothingToRestore)
        #expect(try await mine.git("rev-parse", "HEAD") == mine.git("rev-parse", "origin/main"))

        try mine.write("c.txt", "mine\n")
        let head = try await mine.commitAll("mine")
        try await theyPush("d.txt", "theirs\n", mine: mine, theirs: theirs)
        try await git.fetch(in: mine.url)
        await #expect(throws: GitError.notFastForward) {
            try await git.update(.fastForward, onto: "origin/main", in: mine.url)
        }
        #expect(try await mine.git("rev-parse", "HEAD") == head)
    }

    @Test("A commit that lands after the fast-forward's check is refused by git, not replayed")
    func fastForwardRefusesLateCommit() async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("b.txt", "theirs\n", mine: mine, theirs: theirs)
        try await git.fetch(in: mine.url)
        let folder = mine.url
        let late = CLIGitClient(
            runner: FastForwardStandIn {
                try await TempRepository.git(["commit", "--quiet", "--allow-empty", "-m", "agent's"], in: folder)
            }
        )

        await #expect(throws: GitError.notFastForward) {
            try await late.update(.fastForward, onto: "origin/main", in: mine.url)
        }
        #expect(try await mine.git("log", "--format=%s", "-2") == "agent's\ninit")
        #expect(try await mine.git("stash", "list").isEmpty)
    }

    @Test("Rebase of a branch without commits of its own moves it forward; with some, it replays them")
    func updateRebases() async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("b.txt", "theirs\n", mine: mine, theirs: theirs)
        try await git.fetch(in: mine.url)
        try mine.write("a.txt", "uncommitted\n")
        #expect(try await git.update(.rebase, onto: "origin/main", in: mine.url) == .nothingToRestore)
        #expect(try await mine.git("rev-parse", "HEAD") == mine.git("rev-parse", "origin/main"))

        try await mine.git("stash", "push", "--quiet")
        try mine.write("c.txt", "mine\n")
        try await mine.commitAll("mine")
        try await theyPush("d.txt", "theirs\n", mine: mine, theirs: theirs)
        try await git.fetch(in: mine.url)
        try await mine.git("stash", "pop", "--quiet")
        #expect(try await git.update(.rebase, onto: "origin/main", in: mine.url) == .restored)
        #expect(try await mine.git("log", "--format=%s", "-2") == "mine\ntheirs")
        #expect(mine.read("a.txt") == "uncommitted\n")
    }

    @Test("An update that stops on conflicts is undone and the changes put back", arguments: [PullMode.merge, .rebase])
    func stoppedUpdateIsUndone(mode: PullMode) async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("a.txt", "theirs\n", mine: mine, theirs: theirs)
        try await git.fetch(in: mine.url)
        try mine.write("a.txt", "mine\n")
        let head = try await mine.commitAll("mine")
        try mine.write("other.txt", "untracked\n")
        try mine.write("a.txt", "mine, uncommitted\n")

        await #expect(throws: GitError.updateConflicted(paths: ["a.txt"])) {
            try await git.update(mode, onto: "origin/main", in: mine.url)
        }
        #expect(try await mine.git("rev-parse", "HEAD") == head)
        #expect(try await git.isMerging(in: mine.url) == false)
        #expect(try await git.isRebasing(in: mine.url) == false)
        #expect(mine.read("a.txt") == "mine, uncommitted\n")
        #expect(mine.read("other.txt") == "untracked\n")
        #expect(try await mine.git("stash", "list").isEmpty)
    }

    @Test("Update refuses to overwrite an untracked file with git's own reason, and changes nothing")
    func updateRefusesUntrackedOverwrite() async throws {
        let (mine, theirs) = try await clones()
        try await theyPush("b.txt", "theirs\n", mine: mine, theirs: theirs)
        try await git.fetch(in: mine.url)
        let head = try await mine.git("rev-parse", "HEAD")
        try mine.write("b.txt", "mine, untracked\n")

        do {
            _ = try await git.update(.merge, onto: "origin/main", in: mine.url)
            Issue.record("the update went through")
        } catch GitError.commandFailed(_, _, let message, _) {
            #expect(message.contains("untracked working tree files would be overwritten"))
        }
        #expect(try await mine.git("rev-parse", "HEAD") == head)
        #expect(mine.read("b.txt") == "mine, untracked\n")
    }

    @Test("An upstream deleted on the remote and pruned is gone")
    func goneUpstream() async throws {
        let (mine, _) = try await clones()
        try await git.push(PushRequest(branch: "main", remoteBranch: "topic", setUpstream: true), in: mine.url)
        try await TempRepository.git(["push", "--quiet", "origin", ":topic"], in: mine.url)
        try await git.fetch(in: mine.url)
        // A background fetch leaves FETCH_HEAD to the pulls that check against it.
        #expect(mine.exists(".git/FETCH_HEAD") == false)
        let status = try await git.status(in: mine.url)
        #expect(status.upstream == "origin/topic")
        #expect(status.isUpstreamGone)
        #expect(status.existingUpstream == nil)
    }

    // MARK: - Commit during a merge

    @Test("Commit refuses conflict markers, refuses part of a merge, and concludes a whole one")
    func commitDuringMerge() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "topic")
        try repo.write("a.txt", "topic\n")
        try repo.write("c.txt", "topic\n")
        try await repo.commitAll("topic")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("a.txt", "main\n")
        try await repo.commitAll("main")
        await #expect(throws: GitError.self) { try await repo.git("merge", "--quiet", "topic") }

        await #expect(throws: GitError.unresolvedConflicts(paths: ["a.txt"])) {
            try await git.commit(message: "merge", paths: ["a.txt", "c.txt"], amend: false, in: repo.url)
        }
        #expect(try await git.status(in: repo.url).changes.contains(FileChange(path: "a.txt", kind: .conflicted)))
        // Undoing a stopped pull must not undo the user's own merge.
        await #expect(throws: GitError.mergeInProgress) { try await git.pull(.merge, from: nil, in: repo.url) }
        #expect(try await git.isMerging(in: repo.url))

        try repo.write("a.txt", "resolved\n")
        await #expect(throws: GitError.mergeInProgress) {
            try await git.commit(message: "merge", paths: ["a.txt"], amend: false, in: repo.url)
        }
        _ = try await git.commit(message: "Merge topic", paths: ["a.txt", "c.txt"], amend: false, in: repo.url)
        #expect(try await repo.git("rev-list", "--parents", "-1", "HEAD").split(separator: " ").count == 3)
        #expect(try await repo.git("show", "HEAD:a.txt") == "resolved")
        #expect(try await git.isMerging(in: repo.url) == false)
    }

    @Test("A conflicted file too large to scan is taken as resolved")
    func largeConflictedFile() async throws {
        let repo = try await TempRepository()
        let lines = String(repeating: "line\n", count: CLIGitClient.markerScanLimit / 5)
        try repo.write("big.txt", "base\n" + lines)
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "topic")
        try repo.write("big.txt", "topic\n" + lines)
        try await repo.commitAll("topic")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("big.txt", "main\n" + lines)
        try await repo.commitAll("main")
        await #expect(throws: GitError.self) { try await repo.git("merge", "--quiet", "topic") }

        _ = try await git.commit(message: "Merge topic", paths: ["big.txt"], amend: false, in: repo.url)
        #expect(try await git.isMerging(in: repo.url) == false)
    }
}

/// Runs git as it is and keeps the arguments of every command.
private final class CommandSpy: ProcessRunner {
    private let commands = Mutex<[[String]]>([])

    var arguments: [[String]] { commands.withLock { $0 } }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        commands.withLock { $0.append(request.arguments) }
        return try await TempRepository.runner.run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        commands.withLock { $0.append(request.arguments) }
        return TempRepository.runner.stream(request)
    }
}

/// Runs git as the tests do, except `git pull`, which `pull` stands in for: something else working in the
/// folder while a pull runs.
private struct PullStandIn: ProcessRunner {
    let pull: @Sendable (ProcessRequest) async throws -> ProcessResult

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        request.arguments.contains("pull") ? try await pull(request) : try await TempRepository.runner.run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        TempRepository.runner.stream(request)
    }
}

/// Runs git as the tests do, with `before` first when `merge --ff-only` is about to run: an agent's commit landing
/// right after the update's check.
private struct FastForwardStandIn: ProcessRunner {
    let before: @Sendable () async throws -> Void

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        if request.arguments.contains("--ff-only") { try await before() }
        return try await TempRepository.runner.run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        TempRepository.runner.stream(request)
    }
}
