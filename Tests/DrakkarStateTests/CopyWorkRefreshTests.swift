import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// The full git refresh of agents' copies on a repository on disk: what each kind of change brings to the
/// counts, which git questions a refresh asks again, and the refresh a background fetch leads to.
@Suite("Copy work refresh", .serialized)
@MainActor
struct CopyWorkRefreshTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let runner: CountingRunner
        let repo: URL
        let copyPath: URL
        let project: ProjectStore
        let copy: WorkspaceModel
    }

    /// A project with one agent's copy of `main` on `worktree-agent-a1`, opened and settled.
    private func fixture() async throws -> Fixture {
        let runner = CountingRunner(environment: DiskWorkspaces.environment)
        let disk = try await DiskWorkspaces(serviceRunner: runner)
        let repo = disk.repo()
        let copyPath = try await disk.addClaudeCopy("agent-a1", base: "main", in: repo)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        await runner.settle()
        let copy = try #require(project.agentWorktrees(of: project.main).first)
        return Fixture(disk: disk, runner: runner, repo: repo, copyPath: copyPath, project: project, copy: copy)
    }

    private func refresh(_ fixture: Fixture) async {
        await fixture.project.refreshGit()
        await fixture.runner.settle()
    }

    @Test("A commit in the copy, an edit without one, the parent taking the commit: each shows after a full refresh")
    func changes() async throws {
        let fixture = try await fixture()
        let copy = fixture.copy
        #expect(copy.commitsAhead == 0)
        #expect(copy.uniqueCommits == 0)
        #expect(copy.uncommittedCount == 0)

        try fixture.disk.write("work.txt", "one\ntwo\n", in: fixture.copyPath)
        try await fixture.disk.commitAll("copy work", in: fixture.copyPath)
        await refresh(fixture)
        #expect(copy.commitsAhead == 1)
        #expect(copy.uniqueCommits == 1)
        #expect(copy.uncommittedCount == 0)
        #expect(copy.additions == 2)

        // An edit leaves HEAD, the parent and the index as they were; the working tree is read anyway.
        let index = try await indexFile(of: fixture)
        let indexDate = try modified(index)
        try fixture.disk.write("work.txt", "one\ntwo\nthree\n", in: fixture.copyPath)
        #expect(try modified(index) == indexDate)
        await refresh(fixture)
        #expect(copy.uncommittedCount == 1)
        #expect(copy.additions == 3)
        #expect(copy.commitsAhead == 1)

        // The parent's branch takes the commit: nothing is ahead any more.
        try await fixture.disk.git("merge", "--ff-only", "--quiet", "worktree-agent-a1", in: fixture.repo)
        await refresh(fixture)
        #expect(copy.commitsAhead == 0)
        #expect(copy.uniqueCommits == 0)
        #expect(copy.uncommittedCount == 1)
    }

    @Test("A squash into the parent holds the copy's changes; another branch taking its commits leaves none unique")
    func squashAndOtherBranch() async throws {
        let fixture = try await fixture()
        let copy = fixture.copy
        try fixture.disk.write("work.txt", "one\n", in: fixture.copyPath)
        try await fixture.disk.commitAll("copy work", in: fixture.copyPath)
        await refresh(fixture)
        #expect(copy.commitsAhead == 1)
        #expect(copy.changesInParent == false)

        // A new commit on the parent's branch that has the copy's changes.
        try await fixture.disk.git("merge", "--squash", "--quiet", "worktree-agent-a1", in: fixture.repo)
        try await fixture.disk.git("commit", "--quiet", "-m", "squashed", in: fixture.repo)
        await refresh(fixture)
        #expect(copy.commitsAhead == 1)
        #expect(copy.changesInParent)
        #expect(copy.uniqueCommits == 1)

        // Only the refs moved: a branch that keeps the copy's commit.
        try await fixture.disk.git("branch", "keep", "worktree-agent-a1", in: fixture.repo)
        await refresh(fixture)
        #expect(copy.uniqueCommits == 0)
        #expect(copy.changesInParent)
    }

    @Test("A refresh after which no commit or ref moved asks git no commit counts and no trial merges")
    func unchangedRefresh() async throws {
        let fixture = try await fixture()
        try fixture.disk.write("work.txt", "one\n", in: fixture.copyPath)
        try await fixture.disk.commitAll("copy work", in: fixture.copyPath)
        try await fixture.disk.git("merge", "--squash", "--quiet", "worktree-agent-a1", in: fixture.repo)
        try await fixture.disk.git("commit", "--quiet", "-m", "squashed", in: fixture.repo)
        await refresh(fixture)
        #expect(fixture.copy.changesInParent)

        fixture.runner.reset()
        await refresh(fixture)
        let counts = fixture.runner.counts
        #expect(counts["git rev-list --count", default: 0] == 0)
        #expect(counts["git merge-tree", default: 0] == 0)
        #expect(counts["git for-each-ref", default: 0] == 1)
        #expect(counts["git status", default: 0] == 2)
        #expect(fixture.copy.changesInParent)
        #expect(fixture.copy.commitsAhead == 1)
    }

    @Test("A refresh that checks new copies for what keeps them busy reads each one's work once")
    func newCopiesReadOnce() async throws {
        let runner = CountingRunner(environment: DiskWorkspaces.environment)
        let disk = try await DiskWorkspaces(serviceRunner: runner)
        let repo = disk.repo()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        for name in ["agent-a1", "agent-b2"] {
            let copy = try await disk.addClaudeCopy(name, base: "main", in: repo)
            try disk.write("\(name).txt", "work\n", in: copy)
            try await disk.commitAll("work", in: copy)
        }
        await runner.settle()
        runner.reset()
        await project.refreshGit()
        await runner.settle()
        let copies = project.agentWorktrees(of: project.main)
        #expect(copies.count == 2)
        #expect(copies.allSatisfy { $0.busyReasons != nil && $0.commitsAhead == 1 && $0.uniqueCommits == 1 })
        // The main checkout's and one per copy.
        #expect(runner.counts["git status", default: 0] == 3)
        #expect(runner.counts["git for-each-ref", default: 0] == 1)
    }

    @Test("Work read with refs listed before those of the work shown does not replace it")
    func olderReadDropped() async throws {
        let fixture = try await fixture()
        let copy = fixture.copy
        try fixture.disk.write("work.txt", "one\n", in: fixture.copyPath)
        try await fixture.disk.commitAll("copy work", in: fixture.copyPath)
        let older = await fixture.project.readCopyRefs()
        try await fixture.disk.git("merge", "--ff-only", "--quiet", "worktree-agent-a1", in: fixture.repo)
        let newer = await fixture.project.readCopyRefs()

        await fixture.project.refreshCounts(of: copy, refs: newer)
        #expect(copy.commitsAhead == 0)
        // The older refs still name main before the merge: that read finishing last changes nothing.
        await fixture.project.refreshCounts(of: copy, refs: older)
        #expect(copy.commitsAhead == 0)
    }

    // MARK: - Fetch

    @Test("An empty fetch on activation reads agents' copies alone, without commit counts; a fuller one, all")
    func activationFetch() async throws {
        for brings in [false, true] {
            let runner = CountingRunner(environment: DiskWorkspaces.environment)
            let disk = try await DiskWorkspaces(serviceRunner: runner)
            let repo = disk.repo()
            let remote = disk.base.appending(path: "remote.git", directoryHint: .isDirectory)
            try await disk.git(
                "init",
                "--quiet",
                "--bare",
                "--initial-branch=main",
                remote.path(percentEncoded: false),
                in: disk.base
            )
            try await disk.git("remote", "add", "origin", remote.path(percentEncoded: false), in: repo)
            try await disk.git("push", "--quiet", "--set-upstream", "origin", "main", in: repo)
            try await disk.git("fetch", "--quiet", "origin", in: repo)
            if brings {
                let other = disk.base.appending(path: "other", directoryHint: .isDirectory)
                try await disk.git(
                    "clone",
                    "--quiet",
                    remote.path(percentEncoded: false),
                    other.path(percentEncoded: false),
                    in: disk.base
                )
                try disk.write("theirs.txt", "theirs\n", in: other)
                try await disk.commitAll("theirs", in: other)
                try await disk.git("push", "--quiet", "origin", "main", in: other)
            }
            let copyPath = try await disk.addClaudeCopy("agent-a1", base: "main", in: repo)
            try disk.write("work.txt", "one\n", in: copyPath)
            try await disk.commitAll("copy work", in: copyPath)
            await disk.app.start(launchDirectory: nil)
            let project = await disk.open(repo)
            await runner.settle()
            let window = try #require(disk.app.window(of: project))
            let copy = try #require(project.agentWorktrees(of: project.main).first)
            #expect(copy.uncommittedCount == 0)
            #expect(copy.additions == 1)

            // An edit in an agent's copy, which no folder watch follows.
            try disk.write("work.txt", "one\ntwo\n", in: copyPath)
            runner.reset()
            await disk.app.fetchOnActivation(of: window)?.value
            await runner.settle()
            #expect(runner.counts["git fetch", default: 0] == 1)
            #expect(copy.uncommittedCount == 1, "brings: \(brings)")
            #expect(copy.additions == 2, "brings: \(brings)")
            #expect(copy.commitsAhead == 1, "brings: \(brings)")
            if brings {
                #expect(project.behind == 1)
            } else {
                // The copy alone: neither the main checkout nor the worktree list, and no commit counts.
                #expect(runner.counts["git status", default: 0] == 1)
                #expect(runner.counts["git worktree", default: 0] == 0)
                #expect(runner.counts["git rev-list --count", default: 0] == 0)
                #expect(runner.counts["git merge-tree", default: 0] == 0)
            }
        }
    }

    @Test("A light refresh after an empty fetch starts the full pass once an agent's copy's folder is gone")
    func goneCopyFolder() async throws {
        let fixture = try await fixture()
        try FileManager.default.removeItem(at: fixture.copyPath)
        await fixture.project.refresh(after: .unchanged)
        let deadline = ContinuousClock.now + .seconds(10)
        while !fixture.project.agentWorktrees(of: fixture.project.main).isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(fixture.project.agentWorktrees(of: fixture.project.main).isEmpty)
    }

    // MARK: - Helpers

    private func indexFile(of fixture: Fixture) async throws -> URL {
        let path = try await fixture.disk.git("rev-parse", "--git-path", "index", in: fixture.copyPath)
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("/") ? URL(filePath: trimmed) : fixture.copyPath.appending(path: trimmed)
    }

    private func modified(_ file: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.modificationDate] as? Date
    }
}
