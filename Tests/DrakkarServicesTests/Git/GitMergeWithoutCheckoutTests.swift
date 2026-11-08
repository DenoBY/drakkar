import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("CLIGitClient merge without a checkout", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitMergeWithoutCheckoutTests {
    let git = TempRepository.client

    /// A repository on `main` with `develop` checked out nowhere and a worktree on `worktree-ws-1` holding one
    /// commit `develop` lacks.
    private func workspace(changing path: String = "feature.txt", to content: String = "feature\n") async throws -> (
        TempRepository, URL
    ) {
        let repo = try await TempRepository()
        try repo.write("shared.txt", "line\n")
        try await repo.commitAll("init")
        try await repo.git("branch", "develop")
        let worktree = repo.url.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        try await repo.git("worktree", "add", "--quiet", "-b", "worktree-ws-1", worktree.path(), "develop")
        try repo.write(path, content, in: worktree)
        try await repo.commitAll("work in ws-1", in: worktree)
        try repo.write(".git/info/exclude", "/.worktrees/\n")
        return (repo, worktree)
    }

    private func merge(
        _ strategy: MergeStrategy,
        at tip: String? = nil,
        in repo: TempRepository
    ) async throws -> MergeOutcome {
        let from = try await repo.git("rev-parse", "develop")
        return try await git.mergeWithoutCheckout(
            "worktree-ws-1",
            into: "develop",
            at: tip ?? from,
            strategy: strategy,
            in: repo.url
        )
    }

    @Test("A merge commit on both tips moves the branch; the main checkout and its changes stay as they are")
    func mergeCommit() async throws {
        let (repo, _) = try await workspace()
        let previous = try await repo.git("rev-parse", "develop")
        let branchTip = try await repo.git("rev-parse", "worktree-ws-1")
        let mainBefore = try await repo.git("rev-parse", "main")
        try repo.write("shared.txt", "uncommitted\n")

        let outcome = try await merge(.mergeCommit(message: nil), in: repo)

        guard case .merged(let head, let uncommitted) = outcome else {
            Issue.record("Expected a merge, got \(outcome)")
            return
        }
        #expect(uncommitted == .nothingToRestore)
        #expect(try await repo.git("rev-parse", "develop") == head)
        #expect(try await repo.git("log", "-1", "--format=%P", "develop") == "\(previous) \(branchTip)")
        let subject = try await repo.git("log", "-1", "--format=%s", "develop")
        #expect(subject == "Merge branch 'worktree-ws-1' into develop")
        #expect(try await repo.git("show", "develop:feature.txt") == "feature")
        #expect(try await repo.git("rev-parse", "main") == mainBefore)
        #expect(try await repo.git("branch", "--show-current") == "main")
        #expect(repo.read("shared.txt") == "uncommitted\n")
        #expect(repo.read("feature.txt") == nil)
        #expect(try await repo.git("stash", "list").isEmpty)
    }

    @Test("A squash makes one commit on the branch's tip with the given message")
    func squash() async throws {
        let (repo, _) = try await workspace()
        let previous = try await repo.git("rev-parse", "develop")

        let outcome = try await merge(.squash(message: "Feature in one"), in: repo)

        guard case .merged(let head, _) = outcome else {
            Issue.record("Expected a merge, got \(outcome)")
            return
        }
        #expect(try await repo.git("rev-parse", "develop") == head)
        #expect(try await repo.git("log", "-1", "--format=%P", "develop") == previous)
        #expect(try await repo.git("log", "--format=%s", "develop") == "Feature in one\ninit")
        #expect(try await repo.git("show", "develop:feature.txt") == "feature")
    }

    @Test("A conflict changes nothing and names the files")
    func conflict() async throws {
        let (repo, _) = try await workspace(changing: "shared.txt", to: "theirs\n")
        try await repo.git("switch", "--quiet", "develop")
        try repo.write("shared.txt", "ours\n")
        let ours = try await repo.commitAll("ours")
        try await repo.git("switch", "--quiet", "main")

        let outcome = try await merge(.mergeCommit(message: nil), in: repo)

        #expect(outcome == .conflicted(paths: ["shared.txt"], withUncommittedChanges: false))
        #expect(try await repo.git("rev-parse", "develop") == ours)
    }

    @Test("A branch checked out in another folder is refused, that folder's files left alone")
    func checkedOutElsewhere() async throws {
        let (repo, _) = try await workspace()
        let other = repo.url.appending(path: ".worktrees/develop", directoryHint: .isDirectory)
        try await repo.git("worktree", "add", "--quiet", other.path(), "develop")
        let previous = try await repo.git("rev-parse", "develop")

        do {
            _ = try await merge(.mergeCommit(message: nil), in: repo)
            Issue.record("The merge went through")
        } catch GitError.checkedOutElsewhere(let branch, let folder) {
            #expect(branch == "develop")
            #expect(folder.lastPathComponent == "develop")
        }
        #expect(try await repo.git("rev-parse", "develop") == previous)
        #expect(repo.read("feature.txt", in: other) == nil)
    }

    @Test("A rebase needs the branch checked out")
    func rebaseRefused() async throws {
        let (repo, worktree) = try await workspace()
        let previous = try await repo.git("rev-parse", "develop")
        await #expect(throws: GitError.rebaseNeedsCheckout(branch: "develop")) {
            try await merge(.rebase(branchWorktree: worktree), in: repo)
        }
        #expect(try await repo.git("rev-parse", "develop") == previous)
    }

    @Test("A branch that moved since its tip was read stays where it moved")
    func movedMeanwhile() async throws {
        let (repo, _) = try await workspace()
        let read = try await repo.git("rev-parse", "develop")
        try await repo.git("switch", "--quiet", "develop")
        try repo.write("later.txt", "later\n")
        let later = try await repo.commitAll("later")
        try await repo.git("switch", "--quiet", "main")

        await #expect(throws: GitError.self) {
            try await merge(.mergeCommit(message: nil), at: read, in: repo)
        }
        #expect(try await repo.git("rev-parse", "develop") == later)
    }

    @Test("Undo moves the branch back from the merge by its ref")
    func undo() async throws {
        let (repo, _) = try await workspace()
        let previous = try await repo.git("rev-parse", "develop")
        guard case .merged(let head, _) = try await merge(.mergeCommit(message: nil), in: repo) else {
            Issue.record("Expected a merge")
            return
        }

        let undo = try await git.undoMerge(into: "develop", merged: head, previous: previous, in: repo.url)

        #expect(undo == .undone)
        #expect(try await repo.git("rev-parse", "develop") == previous)
    }
}
