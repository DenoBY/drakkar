import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A synced file both a workspace and main changed in the same lines, settled in Conflicts on real repositories: this
/// Mac's host writes the choice right before git, once every check before it passed.
@Suite("Synced files in Conflicts on disk", .serialized, .hangGuard)
@MainActor
struct ConflictsSyncedOnDiskTests {
    private static let skill = ".claude/skills/build/SKILL.md"
    private static let mains = "one\nmain's\nthree\nfour\n"
    private static let workspaces = "one\nworkspace's\nthree\nfour\n"

    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let workspace: WorkspaceModel

        var repo: URL { disk.repo() }
        var review: ReviewStore { disk.center.store(for: project) }
    }

    /// A repository that keeps `.claude/` out of git, with one workspace whose skill and main's changed the same
    /// line, and a commit of its own; Conflicts is open on the skill after a Merge `way` stopped on it.
    private func stopped(_ way: MergeWay = .mergeCommit) async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".gitignore", ".claude/\n", in: repo)
        try await disk.commitAll("ignore", in: repo)
        try disk.write(Self.skill, "one\ntwo\nthree\nfour\n", in: repo)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        try disk.write(Self.skill, Self.mains, in: repo)
        try disk.write(Self.skill, Self.workspaces, in: workspace.path)
        try disk.write("work.txt", "work\n", in: workspace.path)
        try await disk.commitAll("work", in: workspace.path)
        await project.refreshGit()
        await project.agentCopies.agentFileCheckTask?.value
        let fixture = Fixture(disk: disk, project: project, workspace: workspace)
        let review = fixture.review
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(way, deleteAfter: false)
        guard case .conflict(let conflict) = review.dialog else {
            Issue.record("expected Can't merge cleanly, got \(String(describing: review.notice))")
            throw CancellationError()
        }
        #expect(conflict.files == [ConflictFile(path: Self.skill, conflicts: 1, isAgentFile: true)])
        await review.conflicts.resolveMyself()
        guard case .conflicts(let facts) = review.dialog else {
            Issue.record("expected Conflicts, got \(String(describing: review.notice))")
            throw CancellationError()
        }
        #expect(facts.stage == .syncedOnly)
        #expect(facts.synced.map(\.path) == [Self.skill])
        return fixture
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    @Test("Only synced files in conflict: git is not started, and Merge into main writes the choice first")
    func syncedOnly() async throws {
        let fixture = try await stopped()
        let (review, workspace) = (fixture.review, fixture.workspace)
        #expect(workspace.stoppedOperation == nil)
        await review.conflicts.acceptConflicts(.branch, paths: [Self.skill])
        await review.conflicts.finishConflicts()
        #expect(review.dialog == nil, "\(String(describing: review.notice))")
        #expect(workspace.isMerged)
        #expect(read("work.txt", in: fixture.repo) == "work\n")
        // The choice went into the workspace with main's as the agreed version: the carry after the merge took it.
        #expect(read(Self.skill, in: fixture.repo) == Self.workspaces)
    }

    @Test("A synced file changed since its choice is refused: open again, nothing written, nothing merged")
    func syncedChangedMeanwhile() async throws {
        let fixture = try await stopped()
        let review = fixture.review
        await review.conflicts.acceptConflicts(.incoming, paths: [Self.skill])
        try fixture.disk.write(Self.skill, "one\nworkspace's, edited again\nthree\nfour\n", in: fixture.workspace.path)
        await review.conflicts.finishConflicts()
        #expect(
            review.notice
                == .failure(title: "Nothing merged", detail: "\(Self.skill) changed since you chose. Resolve it again.")
        )
        #expect(read(Self.skill, in: fixture.workspace.path) == "one\nworkspace's, edited again\nthree\nfour\n")
        #expect(read("work.txt", in: fixture.repo) == nil)
        guard case .conflicts(let facts) = review.dialog else {
            Issue.record("expected Conflicts, got \(String(describing: review.dialog))")
            return
        }
        #expect(facts.open.map(\.path) == [Self.skill])
    }

    @Test("Synced choices are written only once Merge's checks passed: a Rebase refused for its agent writes none")
    func syncedNotWrittenWhenMergeRefuses() async throws {
        let fixture = try await stopped(.rebase)
        let (review, workspace) = (fixture.review, fixture.workspace)
        await review.conflicts.acceptConflicts(.incoming, paths: [Self.skill])
        let agent = try #require(fixture.project.tabs(for: workspace).first?.orderedPanes.first)
        fixture.disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: agent.agentID))
        await review.conflicts.finishConflicts()
        #expect(
            review.notice
                == .failure(
                    title: "Nothing merged",
                    detail: WorkspaceHold.agentWorkingBeforeRebase.sentence(of: workspace.name)
                )
        )
        #expect(read(Self.skill, in: workspace.path) == Self.workspaces)
        #expect(read("work.txt", in: fixture.repo) == nil)
        #expect(review.conflicts.conflictsSession(of: workspace)?.syncedChoices[Self.skill] != nil)
    }

    @Test("A merge that fails after the synced choices were written: trying again merges, not calling them changed")
    func syncedWrittenThenMergeFails() async throws {
        let fixture = try await stopped()
        let (review, workspace) = (fixture.review, fixture.workspace)
        await review.conflicts.acceptConflicts(.incoming, paths: [Self.skill])
        // Another git holds main's ref: the merge itself fails once every check passed.
        let lock = fixture.repo.appending(path: ".git/refs/heads/main.lock")
        try Data().write(to: lock)
        await review.conflicts.finishConflicts()
        guard case .failure(let title, _)? = review.notice else {
            Issue.record("expected the failure, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "Merge failed")
        #expect(read(Self.skill, in: workspace.path) == Self.mains)
        #expect(review.conflicts.conflictsSession(of: workspace)?.syncedChoices.isEmpty == true)

        try FileManager.default.removeItem(at: lock)
        await review.conflicts.openConflicts(of: workspace)
        await review.conflicts.finishConflicts()
        #expect(review.dialog == nil, "\(String(describing: review.notice))")
        #expect(workspace.isMerged)
        #expect(read("work.txt", in: fixture.repo) == "work\n")
    }
}
