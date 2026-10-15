import Foundation
import Testing

@testable import DrakkarServices

@Suite("CLIGitClient worktrees and branches", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitClientWorktreeTests {
    let git = TempRepository.client

    private func repositoryWithWorktree() async throws -> (TempRepository, URL) {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        let path = repo.sibling("ws-1")
        try await git.addWorktree(at: path, newBranch: "ws-1", base: "HEAD", in: repo.url)
        return (repo, path)
    }

    @Test("Removing a dirty worktree needs dirty force")
    func removeDirty() async throws {
        let (repo, path) = try await repositoryWithWorktree()
        try repo.write("new.txt", "x", in: path)
        await #expect(throws: GitError.self) {
            try await git.removeWorktree(at: path, force: .none, in: repo.url)
        }
        try await git.removeWorktree(at: path, force: .dirty, in: repo.url)
        #expect(try await git.worktrees(in: repo.url).count == 1)
    }

    @Test("Removing a locked worktree needs locked force or an unlock")
    func removeLocked() async throws {
        let (repo, path) = try await repositoryWithWorktree()
        try await repo.git("worktree", "lock", path.path(percentEncoded: false))
        await #expect(throws: GitError.self) {
            try await git.removeWorktree(at: path, force: .dirty, in: repo.url)
        }
        try await git.removeWorktree(at: path, force: .locked, in: repo.url)
        #expect(try await git.worktrees(in: repo.url).count == 1)

        try await git.addWorktree(at: path, newBranch: "ws-2", base: "HEAD", in: repo.url)
        try await repo.git("worktree", "lock", path.path(percentEncoded: false))
        try await git.unlockWorktree(at: path, in: repo.url)
        try await git.removeWorktree(at: path, force: .none, in: repo.url)
        #expect(try await git.worktrees(in: repo.url).count == 1)
    }

    @Test("The common directory is the main one from a linked worktree")
    func commonDir() async throws {
        let (repo, path) = try await repositoryWithWorktree()
        let expected = repo.url.appending(path: ".git").path(percentEncoded: false)
        func plain(_ url: URL) -> String { url.path(percentEncoded: false).trimmingCharacters(in: ["/"]) }
        #expect("/" + plain(try await git.commonDir(in: path)) == expected)
        #expect("/" + plain(try await git.commonDir(in: repo.url)) == expected)
    }

    @Test("Counts only commits that no other branch and no remote has")
    func uniqueCommits() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try await git.createBranch("topic", at: nil, checkout: true, in: repo.url)
        try repo.write("b.txt", "b")
        try await repo.commitAll("one")
        try repo.write("c.txt", "c")
        try await repo.commitAll("two")
        #expect(try await git.uniqueCommits(branch: "topic", in: repo.url) == 2)

        // Another local branch holds the first commit only.
        try await git.createBranch("other", at: "topic~1", checkout: false, in: repo.url)
        #expect(try await git.uniqueCommits(branch: "topic", in: repo.url) == 1)

        // Merged into main: nothing is unique any more.
        try await git.checkout("main", track: false, in: repo.url)
        try await repo.git("merge", "--ff-only", "--quiet", "topic")
        #expect(try await git.uniqueCommits(branch: "topic", in: repo.url) == 0)
    }

    @Test("Commits that were pushed to a remote are not unique")
    func uniqueCommitsPushed() async throws {
        let remote = try await TempRepository(bare: true)
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try await repo.git("remote", "add", "origin", remote.url.path(percentEncoded: false))
        try await git.createBranch("topic", at: nil, checkout: true, in: repo.url)
        try repo.write("b.txt", "b")
        try await repo.commitAll("one")
        #expect(try await git.uniqueCommits(branch: "topic", in: repo.url) == 1)
        #expect(try await git.remoteBranchExists("topic", remote: "origin", in: repo.url) == false)
        try await repo.git("push", "--quiet", "origin", "topic")
        #expect(try await git.remoteBranchExists("topic", remote: "origin", in: repo.url))
        #expect(try await git.uniqueCommits(branch: "topic", in: repo.url) == 0)
    }

    @Test("Renames a branch and reports which branches exist")
    func rename() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try await git.createBranch("old", at: nil, checkout: false, in: repo.url)
        #expect(try await git.branchExists("old", in: repo.url))
        try await git.renameBranch("old", to: "new", in: repo.url)
        #expect(try await git.branchExists("old", in: repo.url) == false)
        #expect(try await git.branchExists("new", in: repo.url))
    }
}
