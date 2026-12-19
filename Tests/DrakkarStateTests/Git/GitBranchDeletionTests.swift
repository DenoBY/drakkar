import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Deleting branches picked in the Git log", .serialized, .hangGuard)
struct GitBranchDeletionTests {
    /// A repository on `main` with an `origin` in a bare repository next to it.
    ///
    /// - `feature/escape-fields`: two commits of its own, pushed with its upstream on origin;
    /// - `feature/worktree-fix`: at `main`, starred, with its upstream on origin;
    /// - `worktree-wf_01b6360a`: at `main`, also on origin without an upstream;
    /// - `worktree-wf_255ad05c`: one commit of its own, on no remote;
    /// - `worktree-wf_2586755e`: checked out in an agent's copy.
    private struct Fixture {
        let disk: DiskWorkspaces
        let repo: URL
        let remote: URL
        let project: ProjectStore
        let log: GitLogStore
    }

    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let remote = disk.base.appending(path: "remote.git", directoryHint: .isDirectory)
        try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", remote.path(), in: disk.base)
        try await disk.git("remote", "add", "origin", remote.path(), in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "main", in: repo)

        try await disk.git("switch", "--quiet", "--create", "feature/escape-fields", in: repo)
        for number in 1...2 {
            try disk.write("escape.txt", "\(number)\n", in: repo)
            try await disk.commitAll("escape \(number)", in: repo)
        }
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "feature/escape-fields", in: repo)
        try await disk.git("switch", "--quiet", "--create", "worktree-wf_255ad05c", "main", in: repo)
        try disk.write("wf.txt", "1\n", in: repo)
        try await disk.commitAll("wf", in: repo)
        try await disk.git("switch", "--quiet", "main", in: repo)
        try await disk.git("branch", "feature/worktree-fix", in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "feature/worktree-fix", in: repo)
        try await disk.git("branch", "worktree-wf_01b6360a", in: repo)
        try await disk.git("push", "--quiet", "origin", "worktree-wf_01b6360a", in: repo)
        try await disk.addClaudeCopy("wf_2586755e", base: "main", in: repo)

        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        let log = GitLogStore(project: project, services: GitScreenServices(details: disk.client, files: NoFiles()))
        await log.reload()
        return Fixture(disk: disk, repo: repo, remote: remote, project: project, log: log)
    }

    private static func local(_ name: String) -> BranchKey {
        BranchKey(project: nil, ref: "refs/heads/\(name)")
    }

    private static func remote(_ name: String) -> BranchKey {
        BranchKey(project: nil, ref: "refs/remotes/origin/\(name)")
    }

    /// The eight branches of the mixed case: two unmerged, two merged, two on origin, the current one and one
    /// checked out in a worktree.
    private static let mixed: Set<BranchKey> = [
        local("feature/escape-fields"), local("worktree-wf_255ad05c"),
        local("feature/worktree-fix"), local("worktree-wf_01b6360a"),
        remote("feature/escape-fields"), remote("worktree-wf_01b6360a"),
        local("main"), local("worktree-wf_2586755e"),
    ]

    @Test("Mixed branches: merged go at once, unmerged and remote ones ask, the current and a worktree's stay")
    func mixedPlan() async throws {
        let fixture = try await fixture()
        let plan = fixture.log.deletionPlan(for: Self.mixed)
        #expect(plan.merged.map(\.ref.name) == ["feature/worktree-fix", "worktree-wf_01b6360a"])
        #expect(plan.merged.map(\.merge) == [.intoHead, .intoHead])
        // Merged only into its upstream, which goes with it.
        #expect(plan.unmerged.map(\.ref.name) == ["feature/escape-fields", "worktree-wf_255ad05c"])
        #expect(plan.remote.map(\.ref.name) == ["origin/feature/escape-fields", "origin/worktree-wf_01b6360a"])
        #expect(plan.remote.first?.remote == UpstreamRef(remote: "origin", branch: "feature/escape-fields"))
        #expect(plan.kept.map(\.ref.name) == ["main", "worktree-wf_2586755e"])
        #expect(plan.kept.map(\.reason.text) == ["current branch", "checked out in a worktree"])
        #expect(plan.count == 6)
        #expect(plan.asks)
        #expect(plan.note == "2 kept")
        #expect(plan.head == "main")

        let lost = await fixture.log.lostCommits(of: plan)
        #expect(lost == [Self.local("feature/escape-fields"): 2, Self.local("worktree-wf_255ad05c"): 1])
        withExtendedLifetime(fixture.disk) {}
    }

    @Test("Menus: a branch merged into its upstream goes without a question; the current one alone has none to go")
    func menuPlans() async throws {
        let fixture = try await fixture()
        let alone = fixture.log.deletionPlan(for: [Self.local("feature/escape-fields")])
        #expect(alone.merged.map(\.merge) == [.intoUpstream("origin/feature/escape-fields")])
        #expect(!alone.asks)
        #expect(alone.note == nil)

        let current = fixture.log.deletionPlan(for: [Self.local("main")])
        #expect(current.going.isEmpty)
        #expect(current.note == "current branch")

        let merged = fixture.log.deletionPlan(for: [Self.local("feature/worktree-fix"), Self.local("main")])
        #expect(merged.count == 1)
        #expect(!merged.asks)
        #expect(merged.note == "1 kept")
        withExtendedLifetime(fixture.disk) {}
    }

    @Test("Delete removes the branches here and on origin and clears their filter; Undo brings back the local ones")
    func deleteAndUndo() async throws {
        let fixture = try await fixture()
        let (disk, repo, log, project) = (fixture.disk, fixture.repo, fixture.log, fixture.project)
        let escape = try #require(log.refs.first { $0.name == "feature/escape-fields" })
        project.gitState.toggleFavourite(escape)
        var filters = LogFilters()
        filters.branches = [LogBranch(ref: "feature/escape-fields")]
        log.filters = filters
        #expect(await eventually { log.commits.first?.subject == "escape 2" })
        let tips = try await disk.git(
            "for-each-ref",
            "--format=%(refname:short) %(objectname)",
            "refs/heads",
            in: repo
        )

        let result = try #require(await log.deleteBranches(log.deletionPlan(for: Self.mixed)))
        #expect(result.deleted.count == 6)
        #expect(result.failures.isEmpty)
        #expect(result.keptLine == "Kept: main — current branch, worktree-wf_2586755e — checked out in a worktree")
        #expect(log.filters.branches.isEmpty)
        let left = try await disk.git("for-each-ref", "--format=%(refname:short)", "refs/heads", in: repo)
        #expect(left.split(separator: "\n") == ["main", "worktree-wf_2586755e"])
        let onOrigin = try await disk.git("for-each-ref", "--format=%(refname:short)", "refs/heads", in: fixture.remote)
        #expect(onOrigin.split(separator: "\n") == ["feature/worktree-fix", "main"])
        #expect(!log.refs.contains { $0.name == "feature/escape-fields" })
        #expect(!project.gitState.isFavourite(escape))

        let undo = try #require(result.undo)
        #expect(undo.branches.count == 4)
        let restored = try #require(await log.undoDeletion(undo))
        #expect(restored.restored.count == 4)
        #expect(restored.failureLines.isEmpty)
        let back = try await disk.git(
            "for-each-ref",
            "--format=%(refname:short) %(objectname)",
            "refs/heads",
            in: repo
        )
        #expect(back == tips)
        // The remote branch is gone, and the upstream comes back all the same.
        #expect(try await disk.git("config", "branch.feature/escape-fields.remote", in: repo) == "origin")
        #expect(
            try await disk.git("config", "branch.feature/escape-fields.merge", in: repo)
                == "refs/heads/feature/escape-fields"
        )
        #expect(
            try await disk.git("config", "branch.feature/worktree-fix.merge", in: repo)
                == "refs/heads/feature/worktree-fix"
        )
        #expect(log.refs.contains { $0.name == "feature/escape-fields" })
        #expect(project.gitState.isFavourite(escape))
        withExtendedLifetime(disk) {}
    }

    @Test("A branch merged when Delete was chosen and no longer merged when it runs is kept")
    func noLongerMerged() async throws {
        let fixture = try await fixture()
        let (disk, repo, log) = (fixture.disk, fixture.repo, fixture.log)
        // Merged into HEAD only: its branch on origin is not its upstream.
        let plan = log.deletionPlan(for: [Self.local("worktree-wf_01b6360a")])
        #expect(!plan.asks)
        try await disk.git("switch", "--quiet", "--orphan", "lone", in: repo)
        try disk.write("lone.txt", "lone\n", in: repo)
        try await disk.commitAll("lone", in: repo)

        let result = try #require(await log.deleteBranches(plan))
        #expect(result.deleted.isEmpty)
        #expect(result.keptLine == "Kept: worktree-wf_01b6360a — no longer merged")
        #expect(try await disk.git("branch", "--list", "worktree-wf_01b6360a", in: repo).contains("wf_01b6360a"))
        withExtendedLifetime(disk) {}
    }

    @Test("A branch that moved since Delete was chosen is kept, merged or not; the others still go")
    func movedSince() async throws {
        let fixture = try await fixture()
        let (disk, repo, log) = (fixture.disk, fixture.repo, fixture.log)
        let plan = log.deletionPlan(for: [
            Self.local("feature/worktree-fix"), Self.local("worktree-wf_255ad05c"), Self.local("worktree-wf_01b6360a"),
        ])
        #expect(plan.merged.count == 2)
        #expect(plan.unmerged.count == 1)
        try disk.write("main.txt", "main\n", in: repo)
        let main = try await disk.commitAll("main moves", in: repo)
        try await disk.git("branch", "--force", "feature/worktree-fix", "main", in: repo)
        try await disk.git("switch", "--quiet", "worktree-wf_255ad05c", in: repo)
        try disk.write("late.txt", "late\n", in: repo)
        let late = try await disk.commitAll("late", in: repo)
        try await disk.git("switch", "--quiet", "main", in: repo)

        let result = try #require(await log.deleteBranches(plan))
        #expect(result.deleted.map(\.ref.name) == ["worktree-wf_01b6360a"])
        #expect(result.failures.isEmpty)
        #expect(result.keptLine == "Kept: feature/worktree-fix — moved since, worktree-wf_255ad05c — moved since")
        #expect(try await disk.git("rev-parse", "feature/worktree-fix", in: repo) == main)
        #expect(try await disk.git("rev-parse", "worktree-wf_255ad05c", in: repo) == late)
        #expect(result.undo?.branches.map(\.name) == ["worktree-wf_01b6360a"])
        withExtendedLifetime(disk) {}
    }

    @Test("A remote branch pushed to since Delete was chosen stays on origin as moved since; one gone meanwhile went")
    func remoteMovedSince() async throws {
        let fixture = try await fixture()
        let (disk, repo, log, remote) = (fixture.disk, fixture.repo, fixture.log, fixture.remote)
        let picked = ["feature/escape-fields", "feature/worktree-fix", "worktree-wf_01b6360a"].map(Self.remote)
        let plan = log.deletionPlan(for: Set(picked))
        #expect(plan.remote.count == 3)
        // Someone else's push and delete: this repository has not fetched them.
        try await disk.git("update-ref", "refs/heads/feature/escape-fields", "main", in: remote)
        try await disk.git("update-ref", "-d", "refs/heads/feature/worktree-fix", in: remote)
        let pushed = try await disk.git("rev-parse", "main", in: remote)

        let result = try #require(await log.deleteBranches(plan))
        #expect(result.deleted.map(\.ref.name) == ["origin/feature/worktree-fix", "origin/worktree-wf_01b6360a"])
        #expect(result.failures.isEmpty)
        #expect(result.keptLine == "Kept: origin/feature/escape-fields — moved since")
        #expect(try await disk.git("rev-parse", "feature/escape-fields", in: remote) == pushed)
        let onOrigin = try await disk.git("for-each-ref", "--format=%(refname:short)", "refs/heads", in: remote)
        #expect(onOrigin.split(separator: "\n") == ["feature/escape-fields", "main"])
        let tracking = try await disk.git("for-each-ref", "--format=%(refname:short)", "refs/remotes/origin", in: repo)
        #expect(!tracking.contains("origin/feature/worktree-fix"))
        withExtendedLifetime(disk) {}
    }

    @Test("A second Delete or an Undo while a deletion runs is ignored")
    func busy() async throws {
        let harness = Harness(repository: FakeRepository(branches: ["main", "old", "older"]))
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        await log.reload()
        harness.git.branchDeletion.close()
        let plan = log.deletionPlan(for: [Self.local("old")])
        let first = Task { await log.deleteBranches(plan) }
        #expect(await eventually { log.isChangingBranches })
        #expect(await log.deleteBranches(log.deletionPlan(for: [Self.local("older")])) == nil)
        #expect(await log.undoDeletion(BranchDeletionUndo(branches: [])) == nil)
        harness.git.branchDeletion.open()
        let result = try #require(await first.value)
        #expect(result.deleted.map(\.ref.name) == ["old"])
        #expect(!log.isChangingBranches)
        #expect(harness.git.repository.withLock { $0.branches } == ["main", "older"])
    }
}
