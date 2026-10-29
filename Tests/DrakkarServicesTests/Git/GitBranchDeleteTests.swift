import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite(
    "CLIGitClient: unpushed commits, merged branches, deleting and restoring branches",
    .enabled(if: TempRepository.gitAvailable, "git is not installed")
)
struct GitBranchDeleteTests {
    let git = TempRepository.client

    /// A repository on `main` with one commit, pushed to a bare `origin` with `main` as its upstream.
    private struct Pushed {
        let origin: TempRepository
        let repo: TempRepository
        let base: String

        init() async throws {
            origin = try await TempRepository(bare: true)
            repo = try await TempRepository()
            try repo.write("base.txt", "base\n")
            base = try await repo.commitAll("base")
            try await repo.git("remote", "add", "origin", origin.url.path(percentEncoded: false))
            try await repo.git("push", "-q", "-u", "origin", "main")
        }

        /// Commits a new file and returns the commit.
        func commit(_ name: String) async throws -> String {
            try repo.write("\(name).txt", "\(name)\n")
            return try await repo.commitAll(name)
        }

        /// The commit `ref` points to on `origin`, `nil` when it has no such ref.
        func onOrigin(_ ref: String) async -> String? {
            try? await origin.git("rev-parse", "--verify", "--quiet", ref)
        }
    }

    // MARK: - Unpushed

    @Test("HEAD's commits its upstream lacks, a merge among them, are unpushed")
    func unpushedAgainstUpstream() async throws {
        let setup = try await Pushed()
        let repo = setup.repo
        #expect(await git.unpushedHeadCommits(in: repo.url).isEmpty)
        try await repo.git("switch", "-q", "-c", "side")
        let side = try await setup.commit("side")
        try await repo.git("switch", "-q", "main")
        let own = try await setup.commit("own")
        try await repo.git("merge", "-q", "--no-ff", "-m", "merge side", "side")
        let merge = try await repo.git("rev-parse", "HEAD")
        #expect(await git.unpushedHeadCommits(in: repo.url) == [side, own, merge])
    }

    @Test("Against the upstream, not every remote: a commit another remote branch has is still unpushed")
    func upstreamRatherThanRemotes() async throws {
        let setup = try await Pushed()
        let repo = setup.repo
        try await repo.git("switch", "-q", "-c", "feature")
        try await repo.git("push", "-q", "-u", "origin", "feature")
        try await repo.git("switch", "-q", "main")
        let shared = try await setup.commit("shared")
        try await repo.git("push", "-q", "origin", "main")
        try await repo.git("switch", "-q", "feature")
        try await repo.git("merge", "-q", "--ff-only", "main")
        #expect(await git.unpushedHeadCommits(in: repo.url) == [shared])
    }

    @Test("A gone upstream falls back to the remote branches; nothing unpushed is empty")
    func goneUpstream() async throws {
        let setup = try await Pushed()
        let repo = setup.repo
        try await repo.git("switch", "-q", "-c", "gone")
        try await repo.git("push", "-q", "-u", "origin", "gone")
        try await setup.origin.git("branch", "-q", "-D", "gone")
        try await repo.git("fetch", "-q", "--prune")
        #expect(
            try await repo.git("for-each-ref", "--format=%(upstream:trackshort)%(upstream)", "refs/heads/gone")
                == "refs/remotes/origin/gone"
        )
        #expect(await git.unpushedHeadCommits(in: repo.url).isEmpty)
        let own = try await setup.commit("own")
        #expect(await git.unpushedHeadCommits(in: repo.url) == [own])
    }

    @Test("A detached HEAD has no upstream: its commits no remote branch has are unpushed")
    func detachedHead() async throws {
        let setup = try await Pushed()
        let repo = setup.repo
        try await repo.git("switch", "-q", "--detach", "main")
        #expect(await git.unpushedHeadCommits(in: repo.url).isEmpty)
        let own = try await setup.commit("own")
        #expect(await git.unpushedHeadCommits(in: repo.url) == [own])
    }

    @Test("Without a remote, or with nothing fetched from it, nothing is unpushed")
    func withoutRemote() async throws {
        let repo = try await TempRepository()
        #expect(await git.unpushedHeadCommits(in: repo.url).isEmpty)
        try repo.write("a.txt", "a\n")
        try await repo.commitAll("a")
        #expect(await git.unpushedHeadCommits(in: repo.url).isEmpty)
        let origin = try await TempRepository(bare: true)
        try await repo.git("remote", "add", "origin", origin.url.path(percentEncoded: false))
        #expect(await git.unpushedHeadCommits(in: repo.url).isEmpty)
    }

    // MARK: - Merged

    @Test("Merged into HEAD, or only into an upstream that is in sync or ahead; not ahead of it, not gone")
    func mergedBranches() async throws {
        let setup = try await Pushed()
        let repo = setup.repo
        try await repo.git("branch", "old", setup.base)
        try await repo.git("switch", "-q", "-c", "pushed")
        _ = try await setup.commit("pushed")
        try await repo.git("push", "-q", "-u", "origin", "pushed")
        try await repo.git("switch", "-q", "-c", "behind")
        try await repo.git("push", "-q", "-u", "origin", "behind")
        _ = try await setup.commit("behind")
        try await repo.git("push", "-q", "origin", "behind")
        try await repo.git("reset", "-q", "--hard", "HEAD~1")
        try await repo.git("switch", "-q", "-c", "ahead")
        try await repo.git("push", "-q", "-u", "origin", "ahead")
        _ = try await setup.commit("ahead")
        try await repo.git("switch", "-q", "-c", "gone")
        try await repo.git("push", "-q", "-u", "origin", "gone")
        try await repo.git("push", "-q", "origin", "--delete", "gone")
        try await repo.git("switch", "-q", "main")

        let merged = try await git.mergedBranches(in: repo.url)
        #expect(merged.intoHead == ["main", "old"])
        #expect(
            merged.intoUpstream == [
                "main": "refs/remotes/origin/main", "pushed": "refs/remotes/origin/pushed",
                "behind": "refs/remotes/origin/behind",
            ]
        )
        #expect(merged.isMerged("pushed", deleting: ["refs/heads/pushed"]))
        #expect(!merged.isMerged("pushed", deleting: ["refs/heads/pushed", "refs/remotes/origin/pushed"]))
        #expect(merged.isMerged("main", deleting: ["refs/remotes/origin/main"]))
        #expect(!merged.isMerged("ahead", deleting: []))
        #expect(!merged.isMerged("gone", deleting: []))
    }

    // MARK: - Lost commits

    @Test("A branch deleted with its remote branch loses the commits only they had")
    func lostWithRemoteBranch() async throws {
        let setup = try await Pushed()
        let repo = setup.repo
        try await repo.git("switch", "-q", "-c", "x")
        _ = try await setup.commit("x")
        try await repo.git("push", "-q", "-u", "origin", "x")
        try await repo.git("switch", "-q", "main")

        #expect(try await git.lostCommits(deleting: ["refs/heads/x"], in: repo.url) == ["refs/heads/x": 0])
        #expect(
            try await git.lostCommits(deleting: ["refs/heads/x", "refs/remotes/origin/x"], in: repo.url) == [
                "refs/heads/x": 1, "refs/remotes/origin/x": 1,
            ]
        )
    }

    @Test("Two branches deleted together each lose the commits they share; one alone keeps them")
    func lostShared() async throws {
        let setup = try await Pushed()
        let repo = setup.repo
        try await repo.git("switch", "-q", "-c", "a")
        _ = try await setup.commit("shared")
        try await repo.git("branch", "b")
        _ = try await setup.commit("a")
        try await repo.git("switch", "-q", "b")
        _ = try await setup.commit("b")
        try await repo.git("switch", "-q", "main")

        #expect(
            try await git.lostCommits(deleting: ["refs/heads/a", "refs/heads/b"], in: repo.url) == [
                "refs/heads/a": 2, "refs/heads/b": 2,
            ]
        )
        #expect(try await git.lostCommits(deleting: ["refs/heads/a"], in: repo.url) == ["refs/heads/a": 1])
    }

    // MARK: - Deleting and restoring

    @Test("A branch and its remote branch deleted together come back with the upstream it had")
    func deleteAndRestore() async throws {
        let setup = try await Pushed()
        let repo = setup.repo
        try await repo.git("switch", "-q", "-c", "x")
        let tip = try await setup.commit("x")
        try await repo.git("push", "-q", "-u", "origin", "x")
        try await repo.git("switch", "-q", "main")

        let tracking = try #require(try await git.tracking(of: "x", in: repo.url))
        #expect(tracking == BranchTracking(remote: "origin", merge: "refs/heads/x"))
        try await git.deleteBranch("x", at: tip, in: repo.url)
        try await git.deleteRemoteBranch("x", remote: "origin", in: repo.url)
        #expect(await setup.onOrigin("refs/heads/x") == nil)
        #expect(try await !git.remoteBranchExists("x", remote: "origin", in: repo.url))
        #expect(try await git.tracking(of: "x", in: repo.url) == nil)

        try await git.createBranch("x", at: tip, checkout: false, in: repo.url)
        try await git.setTracking(tracking, of: "x", in: repo.url)
        #expect(try await repo.git("rev-parse", "x") == tip)
        #expect(try await repo.git("branch", "--show-current") == "main")
        #expect(try await git.tracking(of: "x", in: repo.url) == tracking)
        #expect(try await repo.git("for-each-ref", "--format=%(upstream)", "refs/heads/x") == "refs/remotes/origin/x")
    }

    @Test("A branch moved off the commit it was seen at, or checked out in a worktree, stays")
    func deleteAtTipRefusals() async throws {
        let setup = try await Pushed()
        let repo = setup.repo
        try await repo.git("branch", "x")
        try await repo.git("config", "branch.x.remote", "origin")
        try await repo.git("config", "branch.x.merge", "refs/heads/x")
        let moved = try await setup.commit("moved")
        try await repo.git("branch", "-f", "x", moved)
        await #expect(throws: GitError.self) {
            try await git.deleteBranch("x", at: setup.base, in: repo.url)
        }
        #expect(try await repo.git("rev-parse", "x") == moved)
        #expect(try await git.tracking(of: "x", in: repo.url) != nil)

        try await git.deleteBranch("x", at: moved, in: repo.url)
        #expect(try await !git.branchExists("x", in: repo.url))
        #expect(try await git.tracking(of: "x", in: repo.url) == nil)

        try await repo.git("branch", "held")
        let folder = repo.url.appending(path: ".worktrees/held", directoryHint: .isDirectory)
        try await repo.git("worktree", "add", "--quiet", folder.path(), "held")
        await #expect(throws: GitError.self) {
            try await git.deleteBranch("held", at: moved, in: repo.url)
        }
        #expect(try await git.branchExists("held", in: repo.url))
        #expect(try await git.branchExists("main", in: repo.url))
        await #expect(throws: GitError.self) {
            try await git.deleteBranch("main", at: moved, in: repo.url)
        }
    }

    @Test("A remote branch already gone counts as deleted; a refusal of the remote is thrown")
    func deleteRemoteRefusals() async throws {
        let setup = try await Pushed()
        let repo = setup.repo
        try await git.deleteRemoteBranch("missing", remote: "origin", in: repo.url)

        try await repo.git("push", "-q", "origin", "main:refs/heads/kept")
        let hook = setup.origin.url.appending(path: "hooks/pre-receive")
        try setup.origin.write("hooks/pre-receive", "#!/bin/sh\necho 'protected branch' >&2\nexit 1\n")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
        await #expect(throws: GitError.pushRejected(.remote(reason: "pre-receive hook declined"))) {
            try await git.deleteRemoteBranch("kept", remote: "origin", in: repo.url)
        }
        #expect(await setup.onOrigin("refs/heads/kept") != nil)
    }
}
