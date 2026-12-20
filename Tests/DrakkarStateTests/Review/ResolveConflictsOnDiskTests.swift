import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Resolve myself on real repositories: the target merged into the workspace in its own folder, resolved
/// there, then merged into the target; and a child's Merge while a rebase waits in its parent.
@Suite("Resolve myself on disk", .serialized, .hangGuard)
@MainActor
struct ResolveConflictsOnDiskTests {
    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    @Test("Conflict, Resolve myself, Accept, Commit and merge: main gets it with the dialog's message, workspace goes")
    func resolveAndMerge() async throws {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        try disk.write("shared.txt", "workspace\n", in: workspace.path)
        try await disk.commitAll("workspace edit", in: workspace.path)
        try disk.write("shared.txt", "main\n", in: repo)
        try await disk.commitAll("main edit", in: repo)
        await project.refreshGit()
        let review = disk.center.store(for: project)

        await review.finish.beginMerge(workspace)
        review.mergeMessage = "Merge fix: the login form"
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        guard case .conflict(let conflict) = review.dialog else {
            Issue.record("expected Can't merge cleanly, got \(String(describing: review.dialog))")
            return
        }
        #expect(conflict.files.map(\.path) == ["shared.txt"])

        await review.conflicts.resolveMyself()
        guard case .conflicts(let facts) = review.dialog else {
            let shown = String(describing: review.dialog)
            Issue.record("expected Conflicts, got \(shown), notice \(String(describing: review.notice))")
            return
        }
        #expect(facts.open.map(\.path) == ["shared.txt"])
        #expect(workspace.stoppedOperation?.isMerge == true)
        #expect(read("shared.txt", in: repo) == "main\n")

        await review.conflicts.acceptConflicts(.branch, paths: ["shared.txt"])
        guard case .conflicts(let resolved) = review.dialog else {
            Issue.record("expected Conflicts, got \(String(describing: review.dialog))")
            return
        }
        #expect(resolved.mainAction == .commitAndMerge)
        #expect(read("shared.txt", in: workspace.path) == "workspace\n")

        await review.conflicts.finishConflicts()
        #expect(review.dialog == nil, "\(String(describing: review.notice))")
        let parents = try await disk.git("rev-list", "--parents", "-1", "HEAD", in: repo)
        #expect(parents.split(separator: " ").count == 3)
        #expect(read("shared.txt", in: repo) == "workspace\n")
        let subject = try await disk.git("log", "-1", "--format=%s", "HEAD^2", in: repo)
        #expect(subject.hasPrefix("Merge branch 'main'"))
        #expect(try await disk.git("log", "-1", "--format=%s", "HEAD", in: repo) == "Merge fix: the login form")
        #expect(review.conflicts.conflictsSession(of: workspace) == nil)
        #expect(!disk.exists(workspace.path))
        #expect(!project.workspaces.contains { $0 === workspace })
    }

    @Test("A child's Merge while a rebase waits in its parent goes into the parent's branch and is refused there")
    func childOfRebasingParent() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "parent")
        try disk.write("shared.txt", "parent\n", in: parent.path)
        try await disk.commitAll("parent edit", in: parent.path)
        let child = try await disk.newWorkspace(in: project, type: "feature", name: "child", base: "feature/parent")
        try disk.write("child.txt", "c\n", in: child.path)
        try await disk.commitAll("child work", in: child.path)
        let markers = WorktreeMarkerStore(git: disk.client)
        var marker = try #require(try await markers.read(in: child.path))
        marker.parent = parent.path.path(percentEncoded: false)
        marker.parentBranch = parent.branch
        try await markers.write(marker, in: child.path)
        try disk.write("shared.txt", "main\n", in: repo)
        try await disk.commitAll("main edit", in: repo)
        // The parent's rebase onto main stops on its edit.
        _ = try? await disk.git("rebase", "main", in: parent.path)
        await project.refreshGit()
        #expect(parent.branch == nil)
        #expect(parent.stoppedOperation?.isMerge == false)
        #expect(parent.name == "parent")

        let review = disk.center.store(for: project)
        let target = review.mergeTarget(of: child)
        #expect(target == MergeTarget(branch: "feature/parent", folder: parent.path, isParent: true))
        await review.finish.beginMerge(child)
        guard case .merge(let facts) = review.dialog else {
            Issue.record("expected the Merge dialog, got \(String(describing: review.dialog))")
            return
        }
        #expect(facts.into == target)
        guard case .parentStopped("parent", .rebase) = facts.refusal else {
            Issue.record("expected the parent's rebase, got \(String(describing: facts.refusal))")
            return
        }
        #expect(facts.refusal?.note == "Parent is rebasing")
    }
}
