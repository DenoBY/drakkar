import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Review's Merge on real repositories, run by this Mac's host: the dialog shows what the host read, the merge goes
/// by what it showed, and the window marks the workspace merged.
@Suite("Review's Merge on disk", .serialized, .hangGuard)
@MainActor
struct ReviewMergeOnDiskTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let workspace: WorkspaceModel

        var repo: URL { disk.repo() }
        var review: ReviewStore { disk.center.store(for: project) }
    }

    /// A repository opened with one workspace whose commits `subjects`, oldest first, each add a file of their own;
    /// `transport` stands between the app and this Mac's host.
    private func fixture(
        commits subjects: [String] = ["first"],
        transport: (@Sendable (any HostTransport) -> any HostTransport)? = nil
    ) async throws -> Fixture {
        let disk = try await DiskWorkspaces(transport: transport)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        for subject in subjects {
            try disk.write("\(subject).txt", "\(subject)\n", in: workspace.path)
            try await disk.commitAll(subject, in: workspace.path)
        }
        await project.refreshGit()
        return Fixture(disk: disk, project: project, workspace: workspace)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    private static func title(_ notice: ReviewNotice?) -> String? {
        guard case .failure(let title, _)? = notice else { return nil }
        return title
    }

    @Test("Merge shows the commits, merges the branch and marks the workspace merged")
    func merge() async throws {
        let fixture = try await fixture(commits: ["first", "second"])
        let (review, workspace) = (fixture.review, fixture.workspace)
        await review.finish.beginMerge(workspace)
        guard case .merge(let facts) = review.dialog else {
            Issue.record("expected the merge dialog, got \(String(describing: review.notice))")
            return
        }
        #expect(facts.branch == workspace.branch)
        #expect(facts.target == "main")
        #expect(facts.commits.map(\.subject) == ["second", "first"])
        #expect(facts.fileCount == 2)
        await review.finish.runMerge(.rebase, deleteAfter: false)
        #expect(review.dialogGeneration > 0 && { if case .none = review.dialog { true } else { false } }())
        #expect(workspace.isMerged)
        // A rebase replays the commits on main in the workspace's folder: main's history is straight.
        let subjects = try await fixture.disk.git("log", "--format=%s", "-3", in: fixture.repo)
        #expect(subjects.split(separator: "\n").prefix(2) == ["second", "first"])
        let tip = try await fixture.disk.git("rev-parse", "main", in: fixture.repo)
        #expect(
            review.notice
                == .merged(
                    name: workspace.name,
                    target: "main",
                    commits: 2,
                    files: 2,
                    workspaceDeleted: false,
                    stash: nil,
                    commit: tip
                )
        )
    }

    // Regression: Merge took the branch as it was at the click, with commits the dialog never listed.
    @Test("Merge takes the tip the dialog listed; a commit or another main branch since merges nothing")
    func mergeTakesShownTip() async throws {
        let fixture = try await fixture()
        let (review, workspace, disk) = (fixture.review, fixture.workspace, fixture.disk)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.squash, deleteAfter: false)
        #expect(read("first.txt", in: fixture.repo) == "first\n")
        let merged = try await disk.git("rev-parse", "main", in: fixture.repo)

        try disk.write("second.txt", "second\n", in: workspace.path)
        try await disk.commitAll("second", in: workspace.path)
        await fixture.project.refreshGit()
        await review.finish.beginMerge(workspace)
        try disk.write("agent.txt", "agent\n", in: workspace.path)
        try await disk.commitAll("agent's", in: workspace.path)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(try await disk.git("rev-parse", "main", in: fixture.repo) == merged)
        #expect(review.dialog == nil)
        #expect(Self.title(review.notice) == "Nothing merged")

        await review.finish.beginMerge(workspace)
        _ = try await disk.git("checkout", "-q", "-b", "release", in: fixture.repo)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(try await disk.git("rev-parse", "main", in: fixture.repo) == merged)
        #expect(read("second.txt", in: fixture.repo) == nil)
        #expect(Self.title(review.notice) == "Nothing merged")
    }

    @Test("A merge that would conflict changes nothing and opens the conflict dialog with counts")
    func conflict() async throws {
        let fixture = try await fixture()
        let (review, workspace, disk) = (fixture.review, fixture.workspace, fixture.disk)
        try disk.write("shared.txt", "workspace\n", in: workspace.path)
        try await disk.commitAll("workspace edit", in: workspace.path)
        try disk.write("shared.txt", "main\n", in: fixture.repo)
        try await disk.commitAll("main edit", in: fixture.repo)
        await fixture.project.refreshGit()
        let head = try await disk.git("rev-parse", "main", in: fixture.repo)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        guard case .conflict(let facts) = review.dialog else {
            Issue.record("expected the conflict dialog, got \(String(describing: review.notice))")
            return
        }
        #expect(facts.files == [ConflictFile(path: "shared.txt", conflicts: 1)])
        #expect(!facts.withUncommittedChanges)
        #expect(!workspace.isMerged)
        #expect(try await disk.git("rev-parse", "main", in: fixture.repo) == head)
    }

    @Test("Closing the Merge dialog while its merge runs stops it before git: nothing goes in, nothing tells of it")
    func closedDialogStopsTheMerge() async throws {
        let held = HeldMerge()
        let fixture = try await fixture(transport: { held.wrap($0) })
        let (review, workspace, disk) = (fixture.review, fixture.workspace, fixture.disk)
        let head = try await disk.git("rev-parse", "main", in: fixture.repo)
        await review.finish.beginMerge(workspace)
        let merging = Task { await review.finish.runMerge(.mergeCommit, deleteAfter: true) }
        // The host has not taken the merge yet: the stop reaches it first.
        #expect(await eventually { held.heldMerges == 1 })
        review.closeDialog()
        await merging.value
        #expect(held.stopsSent == 1)
        #expect(try await disk.git("rev-parse", "main", in: fixture.repo) == head)
        #expect(!workspace.isMerged)
        #expect(FileManager.default.fileExists(atPath: workspace.path.path(percentEncoded: false)))
        #expect(review.notice == nil)
        #expect(review.finish.askedInHost.isEmpty)
    }

    @Test("The merged state goes away once the branch moves on")
    func mergedUntilMoved() async throws {
        let fixture = try await fixture()
        let (review, workspace, disk) = (fixture.review, fixture.workspace, fixture.disk)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(workspace.isMerged)
        try disk.write("later.txt", "later\n", in: workspace.path)
        try await disk.commitAll("later", in: workspace.path)
        await fixture.project.refreshGit()
        #expect(!workspace.isMerged)
    }

    @Test("merge_workspace refuses while a stop waits, before it asks to commit what is uncommitted")
    func agentMergeRefusedWhileStopped() async throws {
        let fixture = try await fixture()
        let (workspace, disk) = (fixture.workspace, fixture.disk)
        try disk.write("shared.txt", "workspace\n", in: workspace.path)
        try await disk.commitAll("workspace edit", in: workspace.path)
        try disk.write("shared.txt", "main\n", in: fixture.repo)
        try await disk.commitAll("main edit", in: fixture.repo)
        // main merged into the workspace stops on the conflict, its file left with markers.
        _ = try? await disk.git("merge", "main", in: workspace.path)
        await fixture.project.refreshGit()
        let head = try await disk.git("rev-parse", "main", in: fixture.repo)
        let result = try await fixture.project.mergeByAgent(workspace)
        #expect(
            result.text
                == "Not merged: A merge of main is stopped halfway in \(workspace.name): the user finishes or aborts it "
                + "in Review. Try again once it is done."
        )
        #expect(try await disk.git("rev-parse", "main", in: fixture.repo) == head)
    }

    @Test("Continue and merge into main finishes the rebase and merges by Rebase")
    func rebaseContinueAndMerge() async throws {
        let fixture = try await fixture()
        let (review, workspace, disk) = (fixture.review, fixture.workspace, fixture.disk)
        try disk.write("shared.txt", "workspace\n", in: workspace.path)
        try await disk.commitAll("workspace edit", in: workspace.path)
        try disk.write("shared.txt", "main\n", in: fixture.repo)
        try await disk.commitAll("main edit", in: fixture.repo)
        await fixture.project.refreshGit()
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.rebase, deleteAfter: false)
        guard case .conflict(let conflict) = review.dialog else {
            Issue.record("expected Can't merge cleanly, got \(String(describing: review.notice))")
            return
        }
        #expect(conflict.way == .rebase)
        await review.conflicts.resolveMyself()
        guard case .conflicts = review.dialog else {
            Issue.record("expected Conflicts, got \(String(describing: review.notice))")
            return
        }
        #expect(workspace.stoppedOperation?.isMerge == false)
        await review.conflicts.acceptConflicts(.branch, paths: ["shared.txt"])
        await review.conflicts.finishConflicts()
        #expect(review.dialog == nil, "\(String(describing: review.notice))")
        #expect(workspace.isMerged)
        #expect(read("shared.txt", in: fixture.repo) == "workspace\n")
        // Replayed on main and fast-forwarded: no merge commit.
        let parents = try await disk.git("rev-list", "--parents", "-1", "main", in: fixture.repo)
        #expect(parents.split(separator: " ").count == 2)
    }
}
