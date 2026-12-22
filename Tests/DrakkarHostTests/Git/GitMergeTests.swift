import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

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

    /// The strategies that merge in main's own folder; a rebase replays the branch in `worktree`.
    private static func strategies(worktree: URL) -> [MergeStrategy] {
        [.mergeCommit(message: nil), .squash(message: "Feature in one"), .rebase(branchWorktree: worktree)]
    }

    @Test("Changes of main the merge does not meet stay where they are, outside the commit, with no stash")
    func unmetChangesStayInPlace() async throws {
        for index in Self.strategies(worktree: URL(filePath: "/")).indices {
            let (repo, worktree) = try await workspace()
            let previous = try await repo.git("rev-parse", "HEAD")
            try repo.write("shared.txt", "uncommitted\n")
            try repo.write("notes.txt", "untracked\n")
            let strategy = Self.strategies(worktree: worktree)[index]
            #expect(try await git.mergeStashReason("worktree-ws-1", in: repo.url) == nil)
            let outcome = try await git.merge("worktree-ws-1", strategy: strategy, in: repo.url)
            guard case .merged(let head, let uncommitted) = outcome else {
                Issue.record("Expected a merge by \(strategy), got \(outcome)")
                continue
            }
            #expect(uncommitted == .nothingToRestore, "\(strategy)")
            #expect(try await repo.git("rev-parse", "HEAD") == head)
            #expect(try await repo.git("diff", "--name-only", previous, head) == "feature.txt", "\(strategy)")
            #expect(try await repo.git("show", "\(head):shared.txt") == "line")
            #expect(repo.read("feature.txt") == "feature\n")
            #expect(repo.read("shared.txt") == "uncommitted\n")
            #expect(repo.read("notes.txt") == "untracked\n")
            #expect(try await repo.git("diff", "--cached", "--name-only").isEmpty)
            #expect(try await repo.git("stash", "list").isEmpty)
        }
    }

    @Test("Changes of main the merge meets go into the stash for it and come back with the merged lines")
    func metChangesStashed() async throws {
        let (repo, _) = try await workspace(changing: "shared.txt", to: "line\nfeature\n")
        try repo.write("shared.txt", "top\nline\n")
        try repo.write("notes.txt", "untracked\n")
        #expect(try await git.mergeStashReason("worktree-ws-1", in: repo.url) == .changes(paths: ["shared.txt"]))
        let outcome = try await git.merge("worktree-ws-1", strategy: .mergeCommit(message: nil), in: repo.url)
        guard case .merged(let head, let uncommitted) = outcome else {
            Issue.record("Expected a merge, got \(outcome)")
            return
        }
        #expect(uncommitted == .restored)
        #expect(try await repo.git("log", "-1", "--format=%P").split(separator: " ").count == 2)
        #expect(try await repo.git("show", "\(head):shared.txt") == "line\nfeature")
        #expect(repo.read("shared.txt") == "top\nline\nfeature\n")
        #expect(repo.read("notes.txt") == "untracked\n")
        #expect(try await repo.git("stash", "list").isEmpty)
    }

    @Test("A file the branch renames meets main's changes at its old path")
    func renameMeetsOldPath() async throws {
        let (repo, worktree) = try await workspace()
        try await repo.git("mv", "shared.txt", "moved.txt", in: worktree)
        try await repo.commitAll("move shared", in: worktree)
        try repo.write("shared.txt", "line\nmain's edit\n")
        #expect(try await git.mergeStashReason("worktree-ws-1", in: repo.url) == .changes(paths: ["shared.txt"]))
    }

    @Test("A staged change of main puts everything into the stash: it stays staged and out of the merge commit")
    func stagedStashed() async throws {
        let (repo, _) = try await workspace()
        try repo.write("other.txt", "someone's\n")
        try await repo.git("add", "other.txt")
        try repo.write("notes.txt", "untracked\n")
        #expect(try await git.mergeStashReason("worktree-ws-1", in: repo.url) == .staged(paths: ["other.txt"]))
        let outcome = try await git.merge("worktree-ws-1", strategy: .mergeCommit(message: nil), in: repo.url)
        guard case .merged(let head, let uncommitted) = outcome else {
            Issue.record("Expected a merge, got \(outcome)")
            return
        }
        #expect(uncommitted == .restored)
        let committed = try await repo.git("ls-tree", "--name-only", head)
        #expect(committed.split(separator: "\n") == ["feature.txt", "shared.txt"])
        #expect(try await repo.git("diff", "--cached", "--name-only") == "other.txt")
        #expect(repo.read("notes.txt") == "untracked\n")
        #expect(try await repo.git("stash", "list").isEmpty)
    }

    @Test("A merge that stops on a conflict names no stash: it changes nothing")
    func conflictNamesNoStash() async throws {
        let (repo, _) = try await workspace(changing: "shared.txt", to: "theirs\n")
        try repo.write("shared.txt", "ours\n")
        try await repo.commitAll("ours")
        try repo.write("shared.txt", "uncommitted\n")
        #expect(try await git.mergeStashReason("worktree-ws-1", in: repo.url) == nil)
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

        // Set aside whatever the merge changes, so that `stash push` runs.
        let outcome = try await git.merge(
            "worktree-ws-1",
            named: "worktree-ws-1",
            strategy: .mergeCommit(message: nil),
            uncommitted: .stashedUntilRestored,
            in: repo.url
        )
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
                uncommitted: .leftInPlace,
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

    private struct Merged {
        /// The commit main had before the merge.
        let previous: String
        /// The commit the merge made.
        let merged: String
        let uncommitted: UncommittedRestore
    }

    /// Merges `worktree-ws-1` into `main` with a merge commit.
    private func mergeWorkspace(
        in repo: TempRepository,
        uncommitted: MergeUncommitted = .stashed
    ) async throws -> Merged {
        let previous = try await repo.git("rev-parse", "HEAD")
        let outcome = try await git.merge(
            "worktree-ws-1",
            named: "worktree-ws-1",
            strategy: .mergeCommit(message: nil),
            uncommitted: uncommitted,
            in: repo.url
        )
        guard case .merged(let head, let restore) = outcome else {
            throw GitError.commandFailed(command: "merge", status: 1, message: "expected a merge, got \(outcome)")
        }
        return Merged(previous: previous, merged: head, uncommitted: restore)
    }

    private func undo(_ merge: Merged, in repo: TempRepository) async throws -> MergeUndo {
        try await git.undoMerge(into: "main", merged: merge.merged, previous: merge.previous, in: repo.url)
    }

    private func isClean(_ repo: TempRepository) async throws -> Bool {
        try await repo.git("status", "--porcelain", "--untracked-files=all").isEmpty
    }

    @Test("Changes that cannot come back stay in the stash of a merge that went in", arguments: [Int32(1), 128])
    func changesThatCannotComeBack(popStatus: Int32) async throws {
        let (repo, _) = try await workspace(changing: "shared.txt", to: "line\nfeature\n")
        try repo.write("shared.txt", "top\nline\n")
        try repo.writeProgram(".git/hooks/post-merge", "#!/bin/sh\necho hooked > shared.txt\n")
        let outcome = try await CLIGitClient(runner: GitWithFailedPopStatus(status: popStatus)).merge(
            "worktree-ws-1",
            strategy: .mergeCommit(message: nil),
            in: repo.url
        )
        let head = try await repo.git("rev-parse", "HEAD")
        let stash = try await repo.git("rev-parse", "refs/stash")
        #expect(outcome == .merged(head: head, uncommitted: .keptInStash(commit: stash)))
        #expect(repo.read("shared.txt") == "hooked\n")
    }

    @Test("Undo puts the checked-out branch back on the commit before the merge, its files with it")
    func undoCheckedOut() async throws {
        let (repo, _) = try await workspace()
        let merge = try await mergeWorkspace(in: repo)
        let undo = try await undo(merge, in: repo)
        #expect(undo == .undone)
        #expect(try await repo.git("rev-parse", "HEAD") == merge.previous)
        #expect(try await repo.git("branch", "--show-current") == "main")
        #expect(try await isClean(repo))
        #expect(repo.read("feature.txt") == nil)
        #expect(repo.read("shared.txt") == "line\n")
    }

    @Test("Undo moves a branch checked out nowhere back by its ref, compared with the merge")
    func undoNotCheckedOut() async throws {
        let (repo, _) = try await workspace()
        let merge = try await mergeWorkspace(in: repo)
        try await repo.git("switch", "--quiet", "-c", "elsewhere")
        let undo = try await undo(merge, in: repo)
        #expect(undo == .undone)
        #expect(try await repo.git("rev-parse", "main") == merge.previous)
        #expect(try await repo.git("rev-parse", "HEAD") == merge.merged)
        #expect(repo.read("feature.txt") == "feature\n")
    }

    @Test("A branch that moved on after the merge stays where it is, checked out or not", arguments: [true, false])
    func undoMoved(checkedOut: Bool) async throws {
        let (repo, _) = try await workspace()
        let merge = try await mergeWorkspace(in: repo)
        try repo.write("later.txt", "later\n")
        let later = try await repo.commitAll("after the merge")
        if !checkedOut { try await repo.git("switch", "--quiet", "--detach") }
        let undo = try await undo(merge, in: repo)
        #expect(undo == .kept(.moved(head: later)))
        #expect(try await repo.git("rev-parse", "main") == later)
        #expect(repo.read("later.txt") == "later\n")
    }

    @Test("A merge not made right on the commit to go back to stays: the commit between them stays with it")
    func undoNotMadeOnPrevious() async throws {
        let (repo, _) = try await workspace()
        let before = try await repo.git("rev-parse", "HEAD")
        try repo.write("between.txt", "between\n")
        let between = try await repo.commitAll("between the read and the merge")
        let merge = try await mergeWorkspace(in: repo)
        #expect(try await repo.git("rev-parse", "\(merge.merged)^1") == between)

        let undo = try await git.undoMerge(into: "main", merged: merge.merged, previous: before, in: repo.url)

        #expect(undo == .kept(.notMadeOnPrevious))
        #expect(try await repo.git("rev-parse", "HEAD") == merge.merged)
        #expect(repo.read("between.txt") == "between\n")
    }

    @Test("A folder with uncommitted changes keeps the merge and the changes")
    func undoDirty() async throws {
        let (repo, _) = try await workspace()
        let merge = try await mergeWorkspace(in: repo)
        try repo.write("shared.txt", "edited after the merge\n")
        let undo = try await undo(merge, in: repo)
        #expect(undo == .kept(.uncommittedChanges(paths: ["shared.txt"])))
        #expect(try await repo.git("rev-parse", "HEAD") == merge.merged)
        #expect(repo.read("shared.txt") == "edited after the merge\n")
        #expect(repo.read("feature.txt") == "feature\n")
    }

    @Test("A branch checked out in another folder stays, that folder's files with it")
    func undoCheckedOutElsewhere() async throws {
        let (repo, _) = try await workspace()
        let merge = try await mergeWorkspace(in: repo)
        try await repo.git("switch", "--quiet", "--detach")
        let other = repo.url.appending(path: ".worktrees/main", directoryHint: .isDirectory)
        try await repo.git("worktree", "add", "--quiet", other.path(), "main")
        let undo = try await undo(merge, in: repo)
        guard case .kept(.checkedOutElsewhere(let folder)) = undo else {
            Issue.record("Expected the branch kept for another folder, got \(undo)")
            return
        }
        #expect(folder.lastPathComponent == "main")
        #expect(try await repo.git("rev-parse", "main") == merge.merged)
        #expect(repo.read("feature.txt", in: other) == "feature\n")
    }

    @Test(
        "Changes set aside by the merge wait in the stash and come back later, after an undo or with the merge",
        arguments: [true, false]
    )
    func setAsideUntilRestored(undoing: Bool) async throws {
        let (repo, _) = try await workspace()
        try repo.write("shared.txt", "uncommitted\n")
        try repo.write("notes.txt", "untracked\n")
        let merge = try await mergeWorkspace(in: repo, uncommitted: .stashedUntilRestored)
        guard case .setAside(let stash) = merge.uncommitted else {
            Issue.record("Expected the changes set aside, got \(merge.uncommitted)")
            return
        }
        #expect(try await isClean(repo))
        #expect(try await repo.git("rev-parse", "refs/stash") == stash)
        if undoing {
            #expect(try await undo(merge, in: repo) == .undone)
            #expect(try await isClean(repo))
            #expect(try await repo.git("rev-parse", "refs/stash") == stash)
        }

        #expect(try await git.restoreUncommitted(stash, in: repo.url) == .restored)
        #expect(try await repo.git("rev-parse", "HEAD") == (undoing ? merge.previous : merge.merged))
        #expect(repo.read("feature.txt") == (undoing ? nil : "feature\n"))
        #expect(repo.read("shared.txt") == "uncommitted\n")
        #expect(repo.read("notes.txt") == "untracked\n")
        #expect(try await repo.git("stash", "list").isEmpty)
    }

    @Test("A cherry-picked commit is held by its patch though the target changed its file again; one not picked is not")
    func cherryPickChangedAgain() async throws {
        let (repo, _) = try await workspace()
        // Main moves first, so the pick is a new commit.
        try repo.write("other.txt", "main\n")
        try await repo.commitAll("main work")
        #expect(try await !git.holds("main", "worktree-ws-1", in: repo.url))

        try await repo.git("cherry-pick", "worktree-ws-1")
        try repo.write("feature.txt", "feature\nmore\n")
        try await repo.commitAll("more on the picked file")
        #expect(try await !git.checkMerge("worktree-ws-1", into: "main", in: repo.url).isClean)
        #expect(try await git.holds("main", "worktree-ws-1", in: repo.url))
    }

    @Test("A pick whose conflict kept the branch's side is held; one resolved with both sides is not")
    func cherryPickConflict() async throws {
        let (repo, _) = try await workspace(changing: "shared.txt", to: "theirs\n")
        try repo.write("shared.txt", "ours\n")
        try await repo.commitAll("ours")
        await #expect(throws: GitError.self) { try await repo.git("cherry-pick", "worktree-ws-1") }
        try repo.write("shared.txt", "ours\ntheirs\n")
        try await repo.commitAll("pick with both sides")
        #expect(try await !git.holds("main", "worktree-ws-1", in: repo.url))

        try repo.write("shared.txt", "theirs\n")
        try await repo.commitAll("keep the branch's side")
        #expect(try await git.holds("main", "worktree-ws-1", in: repo.url))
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

private struct GitWithFailedPopStatus: ProcessRunner {
    let status: Int32

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        let events = TempRepository.runner.stream(request)
        guard request.arguments.contains("pop") else { return events }
        return AsyncThrowingStream { continuation in
            Task {
                do {
                    for try await event in events {
                        if case .exited(let own) = event, own != 0 {
                            continuation.yield(.exited(status))
                        } else {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}
