import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Merge in Review with "Delete workspace after merge" on real repositories: this Mac's host checks the Delete against
/// what the merge read and removes the workspace only while nothing would be lost.
@MainActor
@Suite("Review's Delete after a merge on disk", .serialized, .hangGuard)
struct ReviewMergeDeleteTests {
    private struct Opened {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let review: ReviewStore
        let workspace: WorkspaceModel
        let branch: String
        /// The agent's copy `agent-1` inside the workspace, when the test has one.
        let copy: URL?
    }

    /// A project with one workspace holding one commit of its own, which changes `shared.txt`; `copy` gives it an
    /// agent's copy `agent-1`.
    private func open(copy: Bool = false, mover: WorktreeTrash.Mover? = nil) async throws -> Opened {
        let disk: DiskWorkspaces
        if let mover { disk = try await DiskWorkspaces(mover: mover) } else { disk = try await DiskWorkspaces() }
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        let branch = try #require(workspace.branch)
        try disk.write("shared.txt", "two\n", in: workspace.path)
        try await disk.commitAll("work", in: workspace.path)
        let made = copy ? try await disk.addClaudeCopy("agent-1", base: branch, in: workspace.path) : nil
        await project.refreshGit()
        return Opened(
            disk: disk,
            project: project,
            review: disk.center.store(for: project),
            workspace: workspace,
            branch: branch,
            copy: made
        )
    }

    /// The steps of every removal that ran, in order.
    private func steps(_ opened: Opened) -> [RemovalStep] {
        opened.disk.removals.plans.withLock { $0 }.flatMap { $0 }
    }

    /// Folder names of the worktrees each `remove` step took, in order.
    private func removedFolders(_ opened: Opened) -> [String] {
        steps(opened).compactMap { step -> String? in
            if case .remove(let url, _, _) = step { url.lastPathComponent } else { nil }
        }
    }

    @Test("Delete after a merge commit or a rebase deletes the branch only when it is merged")
    func deleteAfterMerge() async throws {
        for way in [MergeWay.mergeCommit, .rebase] {
            let opened = try await open()
            await opened.review.finish.beginMerge(opened.workspace)
            await opened.review.finish.runMerge(way, deleteAfter: true)
            #expect(steps(opened).contains(.deleteBranch(opened.branch, force: false)), "\(way)")
            await opened.project.refreshGit()
            #expect(opened.project.workspaces.isEmpty, "\(way)")
        }
    }

    @Test("Delete after a squash merge takes the branch with -D at the squashed tip, with the copies in it")
    func squashDeleteWithChild() async throws {
        let opened = try await open(copy: true)
        await opened.review.finish.beginMerge(opened.workspace)
        await opened.review.finish.runMerge(.squash, deleteAfter: true)
        #expect(removedFolders(opened) == ["agent-1", opened.workspace.path.lastPathComponent])
        #expect(steps(opened).contains(.deleteBranch(opened.branch, force: true)), "\(steps(opened))")
    }

    @Test("Delete after a merge keeps a workspace that got new uncommitted files since the Merge dialog opened")
    func deleteAfterMergeWithNewFiles() async throws {
        let opened = try await open()
        await opened.review.finish.beginMerge(opened.workspace)
        try opened.disk.write("new.py", "new\n", in: opened.workspace.path)
        await opened.review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(steps(opened).isEmpty)
        // The merge went in.
        #expect(try await opened.disk.git("show", "main:shared.txt", in: opened.disk.repo()).hasPrefix("two"))
        guard case .failure(let title, let detail) = opened.review.notice else {
            Issue.record("expected the kept notice, got \(String(describing: opened.review.notice))")
            return
        }
        #expect(title == "Merged; \(opened.workspace.name) kept")
        #expect(detail.contains("new.py"))
    }

    @Test("Merge with a Delete that did not go through says why")
    func mergeKeptWorkspaceTellsWhy() async throws {
        let opened = try await open()
        await opened.review.finish.beginMerge(opened.workspace)
        try opened.disk.write("new.py", "new\n", in: opened.workspace.path)
        await opened.review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(removedFolders(opened).isEmpty)
        guard case .failure(let title, let detail) = opened.review.notice else {
            Issue.record("expected the kept notice, got \(String(describing: opened.review.notice))")
            return
        }
        #expect(title == "Merged; \(opened.workspace.name) kept")
        #expect(detail == "New uncommitted files: new.py")
    }

    @Test("Merge with Delete keeps the notice of a failed teardown; a plain one says it merged, at the merge commit")
    func mergeKeepsTeardownNotice() async throws {
        // A folder that cannot go to the trash is erased at once: its teardown runs at Delete, not at the purge.
        let opened = try await open(copy: true, mover: { _, _ in throw POSIXError(.EXDEV) })
        opened.project.updatePreferences { $0.teardownCommand = "echo No such container >&2; exit 1" }
        await opened.review.finish.beginMerge(opened.workspace)
        await opened.review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(removedFolders(opened) == ["agent-1", opened.workspace.path.lastPathComponent])
        guard case .deleted(let title, _, let teardownFailed, _, _) = opened.review.notice else {
            Issue.record("expected the teardown notice, got \(String(describing: opened.review.notice))")
            return
        }
        #expect(title == "Deleted \(opened.workspace.name) · teardown failed")
        #expect(teardownFailed)

        let plain = try await open(copy: true)
        await plain.review.finish.beginMerge(plain.workspace)
        await plain.review.finish.runMerge(.mergeCommit, deleteAfter: true)
        guard case .merged(_, _, _, _, let deleted, _, _, _, _, let commit) = plain.review.notice else {
            Issue.record("expected the merged notice, got \(String(describing: plain.review.notice))")
            return
        }
        #expect(deleted)
        #expect(commit == (try await plain.disk.git("rev-parse", "HEAD", in: plain.disk.repo())))
    }

    @Test("Merge with a Delete that a copy inside keeps names the copy and what holds it")
    func mergeKeptForCopyNamesIt() async throws {
        enum Hold { case files, process, lock, ownFilesListed }
        for hold in [Hold.files, .process, .lock, .ownFilesListed] {
            let opened = try await open(copy: true)
            let copy = try #require(opened.copy)
            let detail: String
            var pid: Int32?
            switch hold {
            case .files, .ownFilesListed:
                try opened.disk.write("wip.py", "wip\n", in: copy)
                try opened.disk.write("notes.md", "notes\n", in: copy)
                detail = "agent-1 has 2 uncommitted files."
                // The workspace's own files the Merge dialog listed are agreed to go; only the copy's work is named.
                if hold == .ownFilesListed { try opened.disk.write("draft.txt", "draft\n", in: opened.workspace.path) }
            case .process:
                let started = try await opened.disk.startProcess(in: copy, named: "node")
                pid = started
                detail = "node (pid \(started)) runs in agent-1."
            case .lock:
                let folder = copy.path(percentEncoded: false)
                _ = try await opened.disk.git("worktree", "lock", "--reason", "backup.", folder, in: opened.disk.repo())
                detail = "agent-1 is locked: backup."
            }
            defer { if let pid { opened.disk.stopProcess(pid) } }
            await opened.project.refreshGit()
            await opened.review.finish.beginMerge(opened.workspace)
            await opened.review.finish.runMerge(.mergeCommit, deleteAfter: true)
            #expect(steps(opened).isEmpty, "\(hold)")
            guard case .failure(let title, let shown) = opened.review.notice else {
                Issue.record("expected the kept notice, got \(String(describing: opened.review.notice))")
                continue
            }
            #expect(title == "Merged; \(opened.workspace.name) kept")
            // A process in the copy runs in the workspace too.
            #expect(shown.hasPrefix(detail), "\(shown)")
            #expect(shown.hasSuffix(" Delete it from Review to confirm."), "\(shown)")
        }
    }
}
