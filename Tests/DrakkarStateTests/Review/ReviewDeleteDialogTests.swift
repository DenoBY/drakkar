import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The Delete dialog of a workspace on real repositories: what it shows, what it asks the user to confirm and what the
/// removal takes once the user agreed.
@MainActor
@Suite("Review's Delete dialog on disk", .serialized, .hangGuard)
struct ReviewDeleteDialogTests {
    private struct Opened {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let review: ReviewStore
        let workspace: WorkspaceModel
        let branch: String
        /// The agent's copy inside the workspace, `agent-1`, when the test has one.
        let copy: URL?
    }

    /// A project with one workspace; `copy` gives it an agent's copy `agent-1` from its branch, `commits` that many
    /// commits of its own.
    private func open(copy: Bool = false, commits: Int = 0, mover: WorktreeTrash.Mover? = nil) async throws -> Opened {
        let disk: DiskWorkspaces
        if let mover { disk = try await DiskWorkspaces(mover: mover) } else { disk = try await DiskWorkspaces() }
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        let branch = try #require(workspace.branch)
        for index in 0..<commits {
            try disk.write("work-\(index).txt", "work\n", in: workspace.path)
            try await disk.commitAll("work \(index)", in: workspace.path)
        }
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

    /// The plans the removals ran, in order.
    private func plans(_ opened: Opened) -> [[RemovalStep]] {
        opened.disk.removals.plans.withLock { $0 }
    }

    /// Folder names of the worktrees each `remove` step took, in order.
    private func removedFolders(_ opened: Opened) -> [String] {
        plans(opened).flatMap { steps in
            steps.compactMap { step -> String? in
                if case .remove(let url, _, _) = step { url.lastPathComponent } else { nil }
            }
        }
    }

    @Test("Delete of a workspace whose agent's copy holds uncommitted work waits for the user's confirmation")
    func childWorkNeedsConfirmation() async throws {
        let opened = try await open(copy: true)
        let copy = try #require(opened.copy)
        try opened.disk.write("wip.py", "wip\n", in: copy)
        await opened.review.finish.beginDelete(opened.workspace)
        let facts = try opened.review.deleteDialog()
        #expect(facts.children.map(\.name) == ["agent-1"])
        #expect(facts.children.first?.uncommitted == ["wip.py"])
        guard case .needsConfirmation(let summary) = facts.outcome else {
            Issue.record("expected a confirmation")
            return
        }
        #expect(summary.losesWork)
        await opened.review.finish.runDelete(choice: facts.defaultChoice)
        #expect(plans(opened).isEmpty)
        #expect(opened.project.workspaces.count == 1)
        var confirmed = facts.defaultChoice
        confirmed.confirmedLosingWork = true
        await opened.review.finish.runDelete(choice: confirmed)
        #expect(removedFolders(opened) == ["agent-1", opened.workspace.path.lastPathComponent])
        let steps = plans(opened).first ?? []
        #expect(steps.contains(.remove(facts.children[0].path, force: .dirty, confirmed: ["wip.py"])))
        #expect(steps.contains(.deleteBranch(opened.branch, force: false)))
        await opened.project.refreshGit()
        #expect(opened.project.workspaces.isEmpty)
    }

    @Test("The first Delete dialog does not let a copy's work go with its Delete button")
    func legacyDialogKeepsChildWork() async throws {
        let opened = try await open(copy: true)
        try opened.disk.write("wip.py", "wip\n", in: try #require(opened.copy))
        await opened.review.finish.beginDelete(opened.workspace)
        await opened.review.runDeleteWithOwnWork()
        #expect(plans(opened).isEmpty)
    }

    @Test("A busy agent's copy needs its own confirmation, then goes")
    func busyChild() async throws {
        let opened = try await open(copy: true)
        let node = try await opened.disk.startProcess(in: try #require(opened.copy), named: "node")
        defer { opened.disk.stopProcess(node) }
        await opened.review.finish.beginDelete(opened.workspace)
        let facts = try opened.review.deleteDialog()
        #expect(facts.children.first?.isBusy == true)
        guard case .needsConfirmation(let summary) = facts.outcome else {
            Issue.record("expected a confirmation")
            return
        }
        #expect(summary.isBusy)
        #expect(!summary.losesWork)
        var confirmed = facts.defaultChoice
        confirmed.confirmedBusy = true
        await opened.review.finish.runDelete(choice: confirmed)
        #expect(removedFolders(opened) == ["agent-1", opened.workspace.path.lastPathComponent])
    }

    @Test("A failed teardown is reported and the removal goes on")
    func teardownFails() async throws {
        // A folder that cannot go to the trash is erased at once: its teardown runs at Delete, not at the purge.
        let opened = try await open(copy: true, mover: { _, _ in throw POSIXError(.EXDEV) })
        let teardown = "echo No such container >&2; exit 1"
        opened.project.updatePreferences { $0.teardownCommand = teardown }
        await opened.review.finish.beginDelete(opened.workspace)
        let facts = try opened.review.deleteDialog()
        #expect(facts.teardown == teardown)
        #expect(facts.outcome == .ready)
        await opened.review.finish.runDelete(choice: facts.defaultChoice)
        let steps = plans(opened).first ?? []
        #expect(steps.firstIndex(of: .teardown(facts.removed.path)) == 1)
        #expect(removedFolders(opened) == ["agent-1", opened.workspace.path.lastPathComponent])
        guard case .deleted(let title, let detail, let teardownFailed, let output, _) = opened.review.notice else {
            Issue.record("expected a teardown notice, got \(String(describing: opened.review.notice))")
            return
        }
        let name = opened.workspace.name
        #expect(title == "Deleted \(name) · teardown failed")
        #expect(teardownFailed)
        #expect(detail.contains("code 1"))
        #expect(detail.contains("No such container"))
        #expect(output == TeardownOutput(workspace: name, text: "No such container"))
    }

    @Test("An unmerged branch stays unless the user agrees to lose its commits")
    func unmergedBranchKept() async throws {
        let opened = try await open(commits: 2)
        await opened.review.finish.beginDelete(opened.workspace)
        let facts = try opened.review.deleteDialog()
        #expect(facts.defaultChoice.deleteBranch == .ifMerged)
        #expect(facts.lostWithBranch == 2)
        #expect(facts.outcome == .ready)
        var force = facts.defaultChoice
        force.deleteBranch = .force
        guard case .needsConfirmation(let summary) = facts.outcome(for: force) else {
            Issue.record("expected a confirmation for -D")
            return
        }
        #expect(summary.entries.last?.lostCommits == 2)
        await opened.review.finish.runDelete(choice: facts.defaultChoice)
        let steps = plans(opened).first ?? []
        #expect(steps.contains(.keepBranch(opened.branch, uniqueCommits: 2)))
        #expect(!steps.contains { if case .deleteBranch = $0 { true } else { false } })
        guard case .deleted(let title, _, let teardownFailed, _, _) = opened.review.notice else {
            Issue.record("expected a kept-branch notice, got \(String(describing: opened.review.notice))")
            return
        }
        #expect(title == "Deleted \(opened.workspace.name); a branch stays")
        #expect(!teardownFailed)
    }

    @Test("The dialog's ticks take a copy's work and the branches of the workspace and its copy")
    func ticksTakeWorkAndBranches() async throws {
        let opened = try await open(copy: true, commits: 2)
        try opened.disk.write("wip.py", "wip\n", in: try #require(opened.copy))
        await opened.review.finish.beginDelete(opened.workspace)
        var consent = DeleteConsent(try opened.review.deleteDialog())
        #expect(consent.needsWorkTick)
        #expect(consent.branchTick?.scope == .worktree(copyBranches: 1))
        #expect(consent.branchTick?.branch == opened.branch)
        #expect(consent.branchTick?.commits == 2)
        #expect(!consent.canDelete)
        await opened.review.finish.runDelete(choice: consent.choice)
        #expect(plans(opened).isEmpty)
        consent.set(.work, to: true)
        consent.set(.branch, to: true)
        #expect(consent.canDelete)
        await opened.review.finish.runDelete(choice: consent.choice)
        #expect(removedFolders(opened) == ["agent-1", opened.workspace.path.lastPathComponent])
        #expect(plans(opened).first?.contains(.deleteBranch(opened.branch, force: true)) == true)
    }

    @Test("Work that appears after the dialog opened is not lost with a confirmation given before it")
    func recheckAfterAwait() async throws {
        let opened = try await open(copy: true)
        await opened.review.finish.beginDelete(opened.workspace)
        let facts = try opened.review.deleteDialog()
        #expect(facts.outcome == .ready)
        try opened.disk.write("late.py", "late\n", in: try #require(opened.copy))
        var confirmed = facts.defaultChoice
        confirmed.confirmedLosingWork = true
        await opened.review.finish.runDelete(choice: confirmed)
        #expect(plans(opened).isEmpty)
        let fresh = try opened.review.deleteDialog()
        #expect(fresh.children.first?.uncommitted == ["late.py"])
        guard case .failure(let title, let detail) = opened.review.notice else {
            Issue.record("expected a notice that it changed")
            return
        }
        #expect(title == "\(opened.workspace.name) not deleted: it changed")
        #expect(detail.contains("late.py"))
    }

    @Test("Delete keeps the workspace's claude with its last screen, removes it with its branch and reviews main")
    func delete() async throws {
        let disk = try await DiskWorkspaces()
        // Inside the repository the dialog shows the folder from the project's root.
        var settings = Settings()
        settings.worktreesFolder = ".worktrees"
        await disk.app.appSettings.save(settings)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        let review = disk.center.store(for: project)
        // A claude typed in the workspace's shell.
        let pane = try #require(project.tabs(for: workspace).first?.orderedPanes.first)
        disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "ws", agentID: pane.agentID))
        review.review(workspace)
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "", text: "Note")
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.folder == ".worktrees/\(workspace.path.lastPathComponent)")
        #expect(facts.branch == workspace.branch)
        #expect(facts.unsentNotes == 1)
        #expect(facts.agent == .claude)
        await review.runDeleteWithOwnWork()
        // As Settings say (`ifMerged`): a branch with nothing of its own goes with `-d`.
        let steps = disk.removals.plans.withLock { $0.first ?? [] }
        #expect(steps.contains(.deleteBranch(try #require(workspace.branch), force: false)))
        await project.refreshGit()
        #expect(project.workspaces.isEmpty)
        #expect(project.tabs(for: workspace).isEmpty)
        #expect(!project.tabs.contains { $0.workspacePath == workspace.path })
        #expect(review.target === project.main)
    }

    @Test("Delete does nothing when the workspace changed after the dialog listed what is lost")
    func deleteChangedWorkspace() async throws {
        let opened = try await open()
        await opened.review.finish.beginDelete(opened.workspace)
        try opened.disk.write("later.py", "later\n", in: opened.workspace.path)
        await opened.review.runDeleteWithOwnWork()
        #expect(plans(opened).isEmpty)
        #expect(opened.project.workspaces.count == 1)
    }

    // MARK: - Through this Mac's host

    @Test("A workspace's Delete dialog is read by this Mac's host and its Delete runs there, with Undo")
    func dialogThroughTheHost() async throws {
        let opened = try await open()
        let path = opened.workspace.path
        await opened.review.finish.beginDelete(opened.workspace)
        let facts = try opened.review.deleteDialog()
        #expect(facts.hostKey != nil)
        #expect(facts.target == "main")
        await opened.review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!opened.disk.exists(path))
        #expect(opened.review.dialog == nil)
        guard case .deleted(let title, _, false, _, let undo?)? = opened.review.notice else {
            Issue.record("expected the deleted notice with Undo, got \(String(describing: opened.review.notice))")
            return
        }
        #expect(title == "\(opened.workspace.name) deleted")
        // The host keeps the trash: Undo brings the folder back through it.
        #expect(opened.disk.app.workspaceTrash.trash.holds(undo.batch))
        await opened.review.finish.undoDelete(undo)
        #expect(opened.disk.exists(path))
    }

    @Test("An agent at work there does not keep the Delete the user confirmed: the dialog showed it")
    func workingAgentGoesWithTheDialogsDelete() async throws {
        let opened = try await open()
        let pane = try #require(opened.project.tabs(for: opened.workspace).first?.orderedPanes.first)
        opened.disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: pane.agentID))
        await opened.review.finish.beginDelete(opened.workspace)
        let facts = try opened.review.deleteDialog()
        #expect(facts.agentBusy)
        await opened.review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!opened.disk.exists(opened.workspace.path))
        #expect(!opened.project.tabs.contains { $0.workspacePath == opened.workspace.path })
    }

    @Test("A Delete whose dialog closed before the host asks before the folders go keeps the workspace, silently")
    func dialogClosedBeforeTheAsk() async throws {
        let opened = try await open()
        await opened.disk.app.start(launchDirectory: nil)
        // The launcher holds the token agents carry.
        _ = await opened.disk.app.hookListening.launcher?.value
        let token = try #require(opened.disk.app.hookListening.agentTokens.first)
        // What an agent left running there stops right before the host asks the window: the user closes the dialog
        // then.
        _ = try await opened.disk.startLeftBehind(in: opened.workspace.path, ["ugrep"], token: token)
        let review = opened.review
        opened.disk.leftBehind.afterStop.withLock { hook in
            hook = { @MainActor in review.closeDialog() }
        }
        await review.finish.beginDelete(opened.workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        #expect(opened.disk.exists(opened.workspace.path))
        #expect(review.notice == nil)
        #expect(!opened.project.tabs(for: opened.workspace).isEmpty)
    }
}
