import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("CLIGitClient for moves and places", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitClientTransferTests {
    let git = TempRepository.client

    private func repository() async throws -> (TempRepository, root: String) {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        return (repo, try await repo.commitAll("init"))
    }

    private func file(_ name: String, beside repo: TempRepository) -> URL {
        repo.url.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
    }

    @Test("Reads HEAD, its branch and roots, and none of them before the first commit")
    func head() async throws {
        let empty = try await TempRepository()
        await #expect(throws: GitError.self) { try await git.headCommit(in: empty.url) }
        await #expect(throws: GitError.self) { try await git.rootCommits(in: empty.url) }

        let (repo, root) = try await repository()
        try repo.write("b.txt", "b")
        let head = try await repo.commitAll("two")
        #expect(try await git.headCommit(in: repo.url) == head)
        #expect(try await git.rootCommits(in: repo.url) == [root])
        #expect(try await git.currentBranch(in: repo.url) == "main")
        try await repo.git("checkout", "--quiet", "--detach")
        #expect(try await git.currentBranch(in: repo.url) == nil)
    }

    @Test("A linked worktree's git directory is its entry under the common one")
    func gitDirectory() async throws {
        let (repo, _) = try await repository()
        let path = repo.sibling("ws-1")
        try await git.addWorktree(at: path, newBranch: "ws-1", base: "HEAD", in: repo.url)
        #expect(try await git.gitDirectory(in: repo.url).lastPathComponent == ".git")
        let entry = try await git.gitDirectory(in: path)
        #expect(entry.lastPathComponent == "ws-1")
        #expect(entry.deletingLastPathComponent().lastPathComponent == "worktrees")
    }

    @Test("Tells which objects are commits or tags the repository has")
    func objects() async throws {
        let (repo, root) = try await repository()
        try await repo.git("tag", "-a", "v1", "-m", "one")
        let tag = try await repo.git("rev-parse", "v1")
        let tree = try await repo.git("rev-parse", "HEAD^{tree}")
        let missing = String(repeating: "0", count: root.count)
        #expect(try await git.hasCommit(root, in: repo.url))
        #expect(try await !git.hasCommit(missing, in: repo.url))
        #expect(try await !git.hasCommit(tree, in: repo.url))
        #expect(try await git.commitsAndTags(among: [root, tag, tree, missing], in: repo.url) == [root, tag])
        #expect(try await git.commitsAndTags(among: [], in: repo.url) == [])
        #expect(Set(try await git.refObjects(in: repo.url)) == [root, tag])
        #expect(try await git.objectBytes(in: repo.url) > 0)
    }

    @Test("Counts a branch's commits that no remote has")
    func branchesOnNoRemote() async throws {
        let (repo, _) = try await repository()
        try await git.createBranch("topic", at: nil, checkout: true, in: repo.url)
        try repo.write("b.txt", "b")
        try await repo.commitAll("two")
        #expect(try await git.localBranchNames(in: repo.url) == ["main", "topic"])
        #expect(try await git.commitsOnNoRemote(branch: "topic", in: repo.url) == 2)

        let remote = try await TempRepository(bare: true)
        try await repo.git("remote", "add", "origin", remote.url.path(percentEncoded: false))
        try await repo.git("push", "--quiet", "origin", "main")
        #expect(try await git.commitsOnNoRemote(branch: "topic", in: repo.url) == 1)
        #expect(try await git.commitsOnNoRemote(branch: "main", in: repo.url) == 0)
    }

    @Test("Bundles a branch's commits but the excluded ones, and nothing when all are excluded")
    func bundles() async throws {
        let (repo, root) = try await repository()
        let other = repo.sibling("other")
        try await repo.git("clone", "--quiet", repo.url.path(percentEncoded: false), other.path(percentEncoded: false))
        try repo.write("b.txt", "b")
        let head = try await repo.commitAll("two")
        let bundle = file("branch.bundle", beside: repo)
        #expect(try await !git.bundle(branch: "main", excluding: [head], into: bundle, in: repo.url))
        #expect(!FileManager.default.fileExists(atPath: bundle.path(percentEncoded: false)))
        #expect(try await git.bundle(branch: "main", excluding: [root], into: bundle, in: repo.url))

        #expect(try await !git.hasCommit(head, in: other))
        try await git.unbundle(bundle, in: other)
        #expect(try await git.hasCommit(head, in: other))

        let all = file("all.bundle", beside: repo)
        try await git.bundleAllRefs(into: all, in: repo.url)
        let refs = try await repo.git("bundle", "list-heads", all.path(percentEncoded: false))
        #expect(refs.contains("refs/heads/main"))
    }

    @Test("Carries the index to another worktree as a patch")
    func indexPatch() async throws {
        let (repo, _) = try await repository()
        let path = repo.sibling("ws-1")
        try await git.addWorktree(at: path, newBranch: "ws-1", base: "HEAD", in: repo.url)
        try repo.write("a.txt", "staged")
        try await repo.git("add", "a.txt")
        try repo.write("a.txt", "unstaged")
        let patch = file("index.patch", beside: repo)
        try await git.writeIndexDiff(to: patch, in: repo.url)
        try await git.applyToIndex(patch, in: path)
        #expect(try await repo.git("show", ":a.txt", in: path) == "staged")
        #expect(repo.read("a.txt", in: path) == "staged")
    }

    @Test("Adds a locked worktree on a branch, moves it and unlocks it, once more without a word")
    func worktrees() async throws {
        let (repo, _) = try await repository()
        try await git.createBranch("topic", at: "HEAD", checkout: false, in: repo.url)
        let draft = repo.sibling("draft")
        try await git.addLockedWorktree(at: draft, branch: "topic", in: repo.url)
        let added = try #require(try await git.worktrees(in: repo.url).first { $0.branch == "topic" })
        #expect(added.lockReason != nil)

        try await git.unlockWorktreeIfLocked(at: draft, in: repo.url)
        try await git.unlockWorktreeIfLocked(at: draft, in: repo.url)
        let placed = repo.sibling("ws-1")
        try await git.moveWorktree(at: draft, to: placed, in: repo.url)
        let moved = try #require(try await git.worktrees(in: repo.url).first { $0.branch == "topic" })
        #expect(moved.path.lastPathComponent == "ws-1")
        #expect(moved.lockReason == nil)
    }

    @Test("Points origin elsewhere, or removes it")
    func origin() async throws {
        let (repo, _) = try await repository()
        try await repo.git("remote", "add", "origin", "https://example.com/a.git")
        try await git.setOrigin("https://example.com/b.git", in: repo.url)
        #expect(try await git.remoteURL(name: "origin", in: repo.url) == "https://example.com/b.git")
        try await git.setOrigin(nil, in: repo.url)
        #expect(try await git.remoteURL(name: "origin", in: repo.url) == nil)
    }

    @Test("Lists status records with renames apart and untracked files")
    func statusRecords() async throws {
        let (repo, _) = try await repository()
        try await repo.git("mv", "a.txt", "b.txt")
        try repo.write("new.txt", "n")
        let records = try await git.statusRecords(in: repo.url).compactMap { String(bytes: $0, encoding: .utf8) }
        #expect(records.count == 3)
        #expect(records.contains { $0.hasPrefix("1 D") && $0.hasSuffix(" a.txt") })
        #expect(records.contains { $0.hasPrefix("1 A") && $0.hasSuffix(" b.txt") })
        #expect(records.contains("? new.txt"))
    }
}
