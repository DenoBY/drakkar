import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("CLIGitClient merge", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitMergeTests {
    let git = TempRepository.client

    /// A repository with `main` and a worktree on `worktree-ws-1` holding one commit main lacks.
    private func workspace(changing path: String = "feature.txt", to content: String = "feature\n") async throws -> (
        TempRepository, URL
    ) {
        let repo = try await TempRepository()
        try repo.write("shared.txt", "line\n")
        try await repo.commitAll("init")
        let worktree = repo.url.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        try await repo.git("worktree", "add", "--quiet", "-b", "worktree-ws-1", worktree.path(), "HEAD")
        try repo.write(path, content, in: worktree)
        try await repo.commitAll("work in ws-1", in: worktree)
        try repo.write(".git/info/exclude", "/.worktrees/\n")
        return (repo, worktree)
    }

    @Test("Check reports a clean merge and conflicting paths without touching files")
    func check() async throws {
        let (repo, _) = try await workspace(changing: "shared.txt", to: "theirs\n")
        let clean = try await git.checkMerge("worktree-ws-1", into: "main", in: repo.url)
        #expect(clean.isClean && clean.tree != nil)
        try repo.write("shared.txt", "ours\n")
        try await repo.commitAll("ours")
        let check = try await git.checkMerge("worktree-ws-1", into: "main", in: repo.url)
        #expect(check.conflictedPaths == ["shared.txt"])
        #expect(check.messages.contains { $0.paths == ["shared.txt"] })
        #expect(repo.read("shared.txt") == "ours\n")
    }

    @Test("Merge commit keeps uncommitted changes of main")
    func mergeCommit() async throws {
        let (repo, _) = try await workspace()
        try repo.write("shared.txt", "uncommitted\n")
        try repo.write("notes.txt", "untracked\n")
        let outcome = try await git.merge("worktree-ws-1", strategy: .mergeCommit(message: nil), in: repo.url)
        guard case .merged(let head, let uncommitted) = outcome else {
            Issue.record("Expected a merge, got \(outcome)")
            return
        }
        #expect(uncommitted == .restored)
        #expect(try await repo.git("rev-parse", "HEAD") == head)
        #expect(try await repo.git("log", "-1", "--format=%P").split(separator: " ").count == 2)
        #expect(repo.read("feature.txt") == "feature\n")
        #expect(repo.read("shared.txt") == "uncommitted\n")
        #expect(repo.read("notes.txt") == "untracked\n")
        #expect(try await repo.git("stash", "list").isEmpty)
    }

    @Test("Squash makes one commit with the given message")
    func squash() async throws {
        let (repo, _) = try await workspace()
        let outcome = try await git.merge("worktree-ws-1", strategy: .squash(message: "Feature in one"), in: repo.url)
        guard case .merged(_, let uncommitted) = outcome else {
            Issue.record("Expected a merge, got \(outcome)")
            return
        }
        #expect(uncommitted == .nothingToRestore)
        #expect(try await repo.git("log", "--format=%s") == "Feature in one\ninit")
        #expect(repo.read("feature.txt") == "feature\n")
    }

    @Test("Rebase replays the branch on main and fast-forwards main")
    func rebase() async throws {
        let (repo, worktree) = try await workspace()
        try repo.write("main-only.txt", "main\n")
        try await repo.commitAll("main moved")
        let outcome = try await git.merge("worktree-ws-1", strategy: .rebase(branchWorktree: worktree), in: repo.url)
        guard case .merged = outcome else {
            Issue.record("Expected a merge, got \(outcome)")
            return
        }
        #expect(try await repo.git("log", "--format=%s") == "work in ws-1\nmain moved\ninit")
        let branchHead = try await repo.git("rev-parse", "worktree-ws-1")
        #expect(try await repo.git("rev-parse", "main") == branchHead)
    }

    @Test("A conflicting branch changes nothing")
    func conflict() async throws {
        let (repo, _) = try await workspace(changing: "shared.txt", to: "theirs\n")
        try repo.write("shared.txt", "ours\n")
        let ours = try await repo.commitAll("ours")
        try repo.write("dirty.txt", "dirty\n")
        let outcome = try await git.merge("worktree-ws-1", strategy: .mergeCommit(message: nil), in: repo.url)
        #expect(outcome == .conflicted(paths: ["shared.txt"], withUncommittedChanges: false))
        #expect(try await repo.git("rev-parse", "HEAD") == ours)
        #expect(repo.read("dirty.txt") == "dirty\n")
        #expect(try await repo.git("stash", "list").isEmpty)
    }

    @Test("Uncommitted changes on the same lines stop the merge before it starts")
    func uncommittedClash() async throws {
        let (repo, _) = try await workspace(changing: "shared.txt", to: "theirs\n")
        let head = try await repo.git("rev-parse", "HEAD")
        try repo.write("shared.txt", "uncommitted\n")
        let outcome = try await git.merge("worktree-ws-1", strategy: .mergeCommit(message: nil), in: repo.url)
        #expect(outcome == .conflicted(paths: ["shared.txt"], withUncommittedChanges: true))
        #expect(try await repo.git("rev-parse", "HEAD") == head)
        #expect(repo.read("shared.txt") == "uncommitted\n")
    }

    @Test("An untracked file where the branch adds one stops the merge")
    func untrackedClash() async throws {
        let (repo, _) = try await workspace()
        try repo.write("feature.txt", "my own untracked copy\n")
        let outcome = try await git.merge("worktree-ws-1", strategy: .squash(message: "x"), in: repo.url)
        #expect(outcome == .conflicted(paths: ["feature.txt"], withUncommittedChanges: true))
        #expect(repo.read("feature.txt") == "my own untracked copy\n")
    }

    @Test("Changes stash push skips leave the user's own stash alone")
    func userStashSurvives() async throws {
        let (repo, _) = try await workspace()
        let library = try await TempRepository()
        try library.write("lib.txt", "lib\n")
        try await library.commitAll("library")
        try await repo.git("-c", "protocol.file.allow=always", "submodule", "add", "--quiet", library.url.path(), "lib")
        try await repo.commitAll("add submodule")
        try repo.write("shared.txt", "user's stashed work\n")
        try await repo.git("stash", "push", "--quiet", "-m", "user")
        let userStash = try await repo.git("rev-parse", "refs/stash")
        try repo.write("lib/lib.txt", "dirty submodule\n")

        let outcome = try await git.merge("worktree-ws-1", strategy: .mergeCommit(message: nil), in: repo.url)
        guard case .merged(_, let uncommitted) = outcome else {
            Issue.record("Expected a merge, got \(outcome)")
            return
        }
        #expect(uncommitted == .nothingToRestore)
        #expect(try await repo.git("rev-parse", "refs/stash") == userStash)
        #expect(try await repo.git("stash", "list", "--format=%s").hasSuffix("user"))
        #expect(repo.read("shared.txt") == "line\n")
        #expect(repo.read("lib/lib.txt") == "dirty submodule\n")
    }

    @Test("Squash refuses a target with staged changes it did not put aside: they stay staged, outside any commit")
    func squashRefusesStaged() async throws {
        let (repo, _) = try await workspace()
        try repo.write("other.txt", "someone's\n")
        try await repo.git("add", "other.txt")
        await #expect(throws: GitError.stagedChanges) {
            try await git.merge(
                "worktree-ws-1",
                named: "worktree-ws-1",
                strategy: .squash(message: "Feature in one"),
                stashingUncommitted: false,
                in: repo.url
            )
        }
        #expect(try await repo.git("log", "--format=%s") == "init")
        #expect(try await repo.git("diff", "--cached", "--name-only") == "other.txt")
        #expect(repo.read("other.txt") == "someone's\n")
        #expect(repo.read("feature.txt") == nil)
    }

    @Test(
        "Rebase leaves a worktree with uncommitted changes as it is, rebase.autoStash or not: git refuses, nothing goes to the stash",
        arguments: [false, true]
    )
    func rebaseKeepsUncommitted(autoStash: Bool) async throws {
        let (repo, worktree) = try await workspace(changing: "shared.txt", to: "line\nfeature\n")
        try await repo.git("config", "rebase.autoStash", String(autoStash))
        try repo.write("main-only.txt", "main\n")
        try await repo.commitAll("main moved")
        try repo.write("shared.txt", "line\nfeature\ndraft\n", in: worktree)
        await #expect(throws: GitError.self) {
            try await git.merge("worktree-ws-1", strategy: .rebase(branchWorktree: worktree), in: repo.url)
        }
        #expect(try await repo.git("stash", "list").isEmpty)
        #expect(repo.read("shared.txt", in: worktree) == "line\nfeature\ndraft\n")
        #expect(repo.read("main-only.txt", in: worktree) == nil)
    }

    @Test("Merging needs a branch checked out")
    func detached() async throws {
        let (repo, _) = try await workspace()
        try await repo.git("switch", "--quiet", "--detach")
        await #expect(throws: GitError.detachedHead) {
            try await git.merge("worktree-ws-1", strategy: .mergeCommit(message: nil), in: repo.url)
        }
    }
}
