import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Clean up of `⑂ N agent worktrees` on a repository on disk: the count, which copies go and which
/// stay, the re-check before each goes, one Undo for all, and copies with and without Drakkar's marker.
@Suite("Clean up agents' copies", .serialized, .hangGuard)
@MainActor
struct CleanCopiesTests {
    private static let session = "3a651bcb-7015-4a40-884c-756d61ef59d2"

    private func head(of repo: URL, disk: DiskWorkspaces) async throws -> String {
        try await disk.git("rev-parse", "HEAD", in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func names(_ going: [CopyCleanupPlan.Going]) -> Set<String> {
        Set(going.map(\.copy.folderName))
    }

    private func undo(of project: ProjectStore) -> DeleteUndo? {
        guard case .removedCopies(_, _, _, let undo) = project.notice else {
            Issue.record("expected a removed-copies notice, got \(String(describing: project.notice))")
            return nil
        }
        return undo
    }

    @Test("The count is known once the project opens, without opening the row")
    func countOnOpen() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let base = try await head(of: repo, disk: disk)
        try await disk.addClaudeCopy("wf_01b6360f-ad1-1", base: base, in: repo)
        let dirty = try await disk.addClaudeCopy("agent-a1", base: base, in: repo)
        try disk.write("README.md", "changed\n", in: dirty)

        let project = await disk.open(repo)
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 1)

        // A copy made later is checked by the refresh that lists it.
        try await disk.addClaudeCopy("agent-b2", base: base, in: repo)
        await project.refreshGit()
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 2)
    }

    @Test("The count comes with the refresh; clean copies go, ones with work or in use stay, wf_ ones included")
    func plan() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let workflow = try await disk.addClaudeCopy("wf_01b6360f-ad1-1", base: base, in: repo)
        try await disk.addClaudeCopy("agent-a1", base: base, in: repo)
        let committed = try await disk.addClaudeCopy("wf_317033e8-b56-3", base: base, in: repo)
        try disk.write("new.txt", "one\ntwo\n", in: committed)
        try await disk.commitAll("copy work", in: committed)
        let dirty = try await disk.addClaudeCopy("editor-fixes-test", base: base, in: repo)
        try disk.write("README.md", "changed\n", in: dirty)
        let busy = try await disk.addClaudeCopy("agent-busy", base: base, in: repo)
        let pid = try await disk.startProcess(in: busy)
        defer { disk.stopProcess(pid) }
        // A copy merged into main loses nothing either.
        let merged = try await disk.addClaudeCopy("wf_merged-2", base: base, in: repo)
        try disk.write("merged.txt", "m\n", in: merged)
        try await disk.commitAll("merged work", in: merged)
        try await disk.git("merge", "--ff-only", "--quiet", "worktree-wf_merged-2", in: repo)
        await project.refreshGit()
        #expect(project.agentWorktrees(of: project.main).count == 6)
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 3)

        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(names(plan.going) == ["wf_01b6360f-ad1-1", "agent-a1", "wf_merged-2"])
        let staying = Dictionary(plan.staying.map { ($0.name, $0.reason) }, uniquingKeysWith: { first, _ in first })
        #expect(staying.count == 3)
        #expect(staying["agent-busy"] == .inUse)
        #expect(
            staying["wf_317033e8-b56-3"]
                == .work(additions: 2, deletions: 0, uncommitted: 0, commits: 1, agentFiles: .none)
        )
        guard case .work(_, _, let uncommitted, _, _) = staying["editor-fixes-test"] else {
            Issue.record("expected editor-fixes-test to stay with work")
            return
        }
        #expect(uncommitted == 1)
        #expect(plan.parentBranch == project.main.branch)
        #expect(disk.exists(workflow))
    }

    @Test("A copy that got a commit after the confirmation stays; Undo brings the rest back at once")
    func recheckAndUndo() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let first = try await disk.addClaudeCopy("wf_aaa-1", base: base, in: repo)
        let second = try await disk.addClaudeCopy("agent-b2", base: base, in: repo)
        let late = try await disk.addClaudeCopy("wf_aaa-3", base: base, in: repo)
        await project.refreshGit()
        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(plan.going.count == 3)

        try disk.write("late.txt", "late\n", in: late)
        try await disk.commitAll("late work", in: late)
        await project.agentCopies.runCleanup(plan)

        #expect(!disk.exists(first) && !disk.exists(second))
        #expect(disk.exists(late))
        #expect(project.agentWorktrees(of: project.main).map(\.folderName) == ["wf_aaa-3"])
        guard case .removedCopies(let title, let detail, true, _) = project.notice else {
            Issue.record("expected a removed-copies notice, got \(String(describing: project.notice))")
            return
        }
        #expect(title == "Deleted 2 clean agent worktrees")
        #expect(detail?.contains("wf_aaa-3") == true)
        // The branches wait for the purge.
        #expect(!(try await disk.git("branch", "--list", "worktree-wf_aaa-1", in: repo)).isEmpty)

        await project.removals.undoMergedRemoval(try #require(undo(of: project)))
        #expect(disk.exists(first) && disk.exists(second))
        await project.refreshGit()
        let back = Set(project.agentWorktrees(of: project.main).map(\.folderName))
        #expect(back == ["wf_aaa-1", "agent-b2", "wf_aaa-3"])
    }

    @Test("A subagent's copy with Drakkar's marker stays while its subagent runs and goes once it stopped")
    func markedCopy() async throws {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let repo = disk.repo()
        let project = await disk.open(repo)
        // A claude pane that works: its subagent counts while it runs it.
        let tab = project.tabState.addTab(in: project.main.path, kind: .claude, start: nil)
        let agent = try #require(tab.orderedPanes.first).agentID
        func send(_ name: ClaudeHookEvent.Name, subagent: String? = nil) {
            disk.app.handle(ClaudeHookEvent(name: name, sessionID: Self.session, agentID: agent, subagentID: subagent))
        }
        send(.sessionStart)
        send(.userPromptSubmit)
        send(.subagentStart, subagent: "a7")
        let scripts = try WorktreeHooks.write(
            in: disk.base.appending(path: "support", directoryHint: .isDirectory)
        )
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": Self.session, "cwd": repo.path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": "agent-a7",
        ])
        let result = try await disk.runner.run(
            ProcessRequest(
                executable: scripts.create.path(percentEncoded: false),
                environment: project.worktrees.workspaceEnvironment(of: tab),
                input: input
            )
        )
        #expect(result.succeeded, "\(result.stderrText)")
        let copy = URL(
            filePath: result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines),
            directoryHint: .isDirectory
        )
        await project.refreshGit()
        #expect(project.agentCopies.subagentCopies().count == 1)

        let busy = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(busy.going.isEmpty)
        #expect(busy.staying.map(\.reason) == [.inUse])
        // Clean, but its row says working and "N clean" leaves it out.
        let row = try #require(project.agentCopies.subagentCopies().first?.copy)
        #expect(project.agentCopies.copyState(of: row) == .working)
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 0)

        // On a branch of its own Drakkar's automatic removal leaves it to the user.
        try await disk.git("checkout", "--quiet", "-b", "mine", in: copy)
        send(.subagentStop, subagent: "a7")
        await project.refreshGit()
        #expect(await eventually { project.agentCopies.removalCheckTask == nil && project.watch.refreshTask == nil })
        #expect(disk.exists(copy))
        await project.worktrees.refreshBusy()
        let stopped = try #require(project.agentWorktrees(of: project.main).first)
        #expect(project.agentCopies.copyState(of: stopped) == .clean)
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 1)

        let free = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(free.going.count == 1)
        await project.agentCopies.runCleanup(free)
        #expect(!disk.exists(copy))
        #expect(project.agentCopies.subagentCopies().isEmpty)
    }

    @Test("A pushed copy after criss-cross merges is not counted clean and stays with its commits named")
    func pushedAfterCrissCross() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let copy = try await disk.addClaudeCopy("editor-fixes-test", base: base, in: repo)
        try disk.write("b.txt", "b\n", in: copy)
        let onCopy = try await disk.commitAll("b", in: copy)
        try disk.write("a.txt", "a\n", in: repo)
        let onMain = try await disk.commitAll("a", in: repo)
        try await disk.git("merge", "--quiet", "--no-edit", onCopy, in: repo)
        try await disk.git("merge", "--quiet", "--no-edit", onMain, in: copy)
        try disk.write("c.txt", "c\nc\n", in: copy)
        let tip = try await disk.commitAll("c", in: copy)
        // Pushed: another branch holds every commit, so none is unique.
        try await disk.git("update-ref", "refs/remotes/origin/test/editor-fixes", tip, in: repo)
        await project.refreshGit()
        await project.worktrees.refreshBusy()

        let row = try #require(project.agentWorktrees(of: project.main).first)
        #expect(row.uniqueCommits == 0)
        #expect(row.commitsAhead == 2)
        #expect(row.additions > 0)
        #expect(row.copyState != .clean)
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 0)

        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(plan.going.isEmpty)
        guard case .work(_, _, _, let commits, _) = plan.staying.first?.reason else {
            Issue.record("expected editor-fixes-test to stay with work, got \(plan.staying)")
            return
        }
        #expect(commits == 2)
        guard case .done(_, let detail) = project.notice else {
            Issue.record("expected a notice, got \(String(describing: project.notice))")
            return
        }
        #expect(detail.contains("editor-fixes-test"))
        #expect(disk.exists(copy))
    }

    @Test("A lock left by a dead claude is cleared and its copy goes; a live or foreign lock keeps one, named")
    func locks() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let stale = try await disk.addClaudeCopy("wf_stale-1", base: base, in: repo)
        let dead = try await disk.startProcess(in: disk.base)
        let deadStart = try await disk.startTime(of: dead)
        disk.stopProcess(dead)
        try await disk.lockAsClaude(stale, pid: dead, start: deadStart, in: repo)
        let live = try await disk.addClaudeCopy("agent-live", base: base, in: repo)
        let claude = try await disk.startProcess(in: disk.base)
        defer { disk.stopProcess(claude) }
        let start = try await disk.startTime(of: claude)
        try await disk.lockAsClaude(live, pid: claude, start: start, in: repo)
        try disk.writeSession(pid: claude, cwd: live, start: start)
        let foreign = try await disk.addClaudeCopy("wf_foreign-1", base: base, in: repo)
        try await disk.git("worktree", "lock", "--reason", "backup tool", foreign.path(percentEncoded: false), in: repo)
        await project.refreshGit()
        await project.worktrees.refreshBusy()
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 1)

        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(names(plan.going) == ["wf_stale-1"])
        let staying = Dictionary(plan.staying.map { ($0.name, $0.reason) }, uniquingKeysWith: { first, _ in first })
        #expect(staying["agent-live"] == .locked("locked by Claude (pid \(claude))"))
        #expect(staying["wf_foreign-1"] == .locked("locked: backup tool"))

        await project.agentCopies.runCleanup(plan)
        #expect(!disk.exists(stale))
        #expect(disk.exists(live) && disk.exists(foreign))
        guard case .removedCopies(let title, _, false, _) = project.notice else {
            Issue.record("expected a removed-copies notice, got \(String(describing: project.notice))")
            return
        }
        #expect(title == "Deleted 1 clean agent worktree")
    }

    @Test("A copy git cannot remove is named in the notice with the reason")
    func failureShowsReason() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let copy = try await disk.addClaudeCopy("wf_stuck-1", base: base, in: repo)
        await project.refreshGit()
        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(plan.going.count == 1)

        // Neither the move to the trash nor `git worktree remove` can take the folder out.
        let folder = copy.deletingLastPathComponent().path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        await project.agentCopies.runCleanup(plan)

        #expect(disk.exists(copy))
        guard case .failure(let title, let detail) = project.notice else {
            Issue.record("expected a failure notice, got \(String(describing: project.notice))")
            return
        }
        #expect(title == "No agent worktrees deleted")
        #expect(detail.contains("wf_stuck-1 not deleted: "))
        #expect(detail.count > "wf_stuck-1 not deleted: ".count)
    }

    // MARK: - Changes already in the parent

    /// A copy `editor-fixes-test` with two commits whose changes main took as one squash commit.
    private func squashedCopy(_ disk: DiskWorkspaces, project: ProjectStore) async throws -> URL {
        let repo = disk.repo()
        let base = try await head(of: repo, disk: disk)
        let copy = try await disk.addClaudeCopy("editor-fixes-test", base: base, in: repo)
        try disk.write("a.txt", "a\n", in: copy)
        try await disk.commitAll("a", in: copy)
        try disk.write("b.txt", "b\n", in: copy)
        try await disk.commitAll("b", in: copy)
        try await disk.git("merge", "--squash", "--quiet", "worktree-editor-fixes-test", in: repo)
        try await disk.commitAll("editor fixes", in: repo)
        await project.refreshGit()
        await project.worktrees.refreshBusy()
        return copy
    }

    @Test("A copy squashed into main shows merged and goes; the purge deletes its branch")
    func squashedCopyGoes() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let copy = try await squashedCopy(disk, project: project)

        let row = try #require(project.agentWorktrees(of: project.main).first)
        #expect(row.commitsAhead == 2)
        #expect(row.changesInParent)
        #expect(row.copyState == .merged)
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 1)

        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(names(plan.going) == ["editor-fixes-test"])
        await project.agentCopies.runCleanup(plan)
        #expect(!disk.exists(copy))
        #expect(!(try await disk.git("branch", "--list", "worktree-editor-fixes-test", in: repo)).isEmpty)

        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.git("branch", "--list", "worktree-editor-fixes-test", in: repo).isEmpty)
    }

    @Test("A copy with a change main lacks is not clean, though its other commit was squashed into main")
    func newChangeStays() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let copy = try await squashedCopy(disk, project: project)
        try disk.write("c.txt", "c\n", in: copy)
        try await disk.commitAll("c", in: copy)
        await project.worktrees.refreshBusy()

        let row = try #require(project.agentWorktrees(of: project.main).first)
        #expect(!row.changesInParent)
        #expect(row.copyState == .unmerged(additions: row.additions, deletions: row.deletions))
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 0)
        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(plan.going.isEmpty)
        #expect(disk.exists(copy))
    }

    /// A copy of `workspace` at `.claude/worktrees/<name>` on a new `branch`, with a commit merged into
    /// the workspace's branch only.
    private func mergedCopy(_ name: String, branch: String, of workspace: URL, disk: DiskWorkspaces) async throws
        -> URL
    {
        let copy = workspace.appending(path: ".claude/worktrees/\(name)", directoryHint: .isDirectory)
        let folder = copy.path(percentEncoded: false)
        try await disk.git("worktree", "add", "--quiet", "-b", branch, folder, in: workspace)
        try disk.write("\(name).txt", "\(name)\n", in: copy)
        try await disk.commitAll("work of \(name)", in: copy)
        try await disk.git("merge", "--ff-only", "--quiet", branch, in: workspace)
        return copy
    }

    @Test("Under a workspace the purge deletes a merged drakkar/ copy branch; a user's branch stays, as before")
    func workspaceCopyBranchGoes() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        let service = try await mergedCopy("wf_ws-1", branch: "drakkar/wf_ws-1", of: workspace.path, disk: disk)
        let users = try await mergedCopy("x", branch: "feature/x", of: workspace.path, disk: disk)
        await project.refreshGit()

        let plan = try #require(await project.agentCopies.planCleanup(under: workspace.path))
        #expect(names(plan.going) == ["wf_ws-1", "x"])
        await project.agentCopies.runCleanup(plan)
        #expect(!disk.exists(service) && !disk.exists(users))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        // Merged into the workspace only: `-d` asks the workspace for the hook's branch, main for any other.
        #expect(try await disk.git("branch", "--list", "drakkar/wf_ws-1", in: repo).isEmpty)
        #expect(!(try await disk.git("branch", "--list", "feature/x", in: repo)).isEmpty)
    }

    @Test("A copy whose branch a terminal merges into main is not unmerged after the refresh")
    func mergedOutsideReadsAgain() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let first = try await disk.addClaudeCopy("agent-m1", base: base, in: repo)
        let second = try await disk.addClaudeCopy("agent-m2", base: base, in: repo)
        try disk.write("m1.txt", "m1\n", in: first)
        try await disk.commitAll("first work", in: first)
        try disk.write("m2.txt", "m2\n", in: second)
        try await disk.commitAll("second work", in: second)
        await project.refreshGit()
        await project.worktrees.refreshBusy()
        let rows = project.agentWorktrees(of: project.main)
        let firstRow = try #require(rows.first { $0.folderName == "agent-m1" })
        let secondRow = try #require(rows.first { $0.folderName == "agent-m2" })
        #expect(firstRow.copyState == .unmerged(additions: 1, deletions: 0))

        try await disk.git("merge", "--no-ff", "--quiet", "--no-edit", "worktree-agent-m1", in: repo)
        await project.refreshGit()
        #expect(firstRow.copyState == .clean)
        #expect(secondRow.copyState == .unmerged(additions: 1, deletions: 0))

        try await disk.git("merge", "--no-ff", "--quiet", "--no-edit", "worktree-agent-m2", in: repo)
        await project.refreshGit()
        #expect(firstRow.copyState == .clean)
        #expect(secondRow.copyState == .clean)
    }

    @Test("A copy of a workspace is read again when the workspace's branch takes it in from a terminal")
    func mergedIntoWorkspaceOutsideReadsAgain() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        let branch = try #require(workspace.branch)
        let copy = workspace.path.appending(path: ".claude/worktrees/agent-w1", directoryHint: .isDirectory)
        try await disk.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "drakkar/agent-w1",
            copy.path(percentEncoded: false),
            in: workspace.path
        )
        try disk.write("w1.txt", "w1\n", in: copy)
        try await disk.commitAll("copy work", in: copy)
        await project.refreshGit()
        await project.worktrees.refreshBusy()
        let row = try #require(project.agentWorktrees(of: workspace).first)
        #expect(row.copyState == .unmerged(additions: 1, deletions: 0))

        try await disk.git("merge", "--no-ff", "--quiet", "--no-edit", "drakkar/agent-w1", in: workspace.path)
        await project.refreshGit(
            .paths([repo.appending(path: ".git/refs/heads/\(branch)").path(percentEncoded: false)])
        )
        #expect(row.copyState == .clean)
    }

    @Test("A copy with unmerged work reads working while its agent runs, and unmerged again once it stopped")
    func workingOverUnmerged() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let copy = try await disk.addClaudeCopy("wf_busy-1", base: base, in: repo)
        try disk.write("b.txt", "b\n", in: copy)
        try await disk.commitAll("copy work", in: copy)
        let tab = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)
        let agent = try #require(tab.orderedPanes.first).agentID
        func send(_ name: ClaudeHookEvent.Name) {
            disk.app.handle(
                ClaudeHookEvent(name: name, sessionID: Self.session, agentID: agent, subagentID: "w2", cwd: copy)
            )
        }
        send(.subagentStart)
        await project.refreshGit()
        await project.worktrees.refreshBusy()
        let row = try #require(project.agentWorktrees(of: project.main).first)
        guard case .unmerged = row.copyState else {
            Issue.record("expected unmerged work, got \(String(describing: row.copyState))")
            return
        }
        #expect(project.agentCopies.copyState(of: row) == .working)
        #expect(row.additions == 1)

        send(.subagentStop)
        #expect(project.agentCopies.copyState(of: row) == row.copyState)
    }

    @Test("Clean up keeps an unmarked workflow copy whose agent has not stopped, though no busy claude pane runs it")
    func workflowWithoutLiveRunnerStays() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let copy = try await disk.addClaudeCopy("wf_out-1", base: base, in: repo)
        // Its pane is no working claude: Quit's live check says no, the subagent never stopped.
        let tab = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)
        let agent = try #require(tab.orderedPanes.first).agentID
        disk.app.handle(
            ClaudeHookEvent(name: .subagentStart, sessionID: Self.session, agentID: agent, subagentID: "w1", cwd: copy)
        )
        await project.refreshGit()

        let row = try #require(project.agentWorktrees(of: project.main).first)
        #expect(project.agentCopies.copyState(of: row) == .working)
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 0)
        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(plan.going.isEmpty)
        #expect(plan.staying.map(\.reason) == [.inUse])
    }

    @Test("The purge keeps a cleaned-up copy's branch that another worktree has checked out")
    func checkedOutBranchStays() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let copy = try await disk.addClaudeCopy("wf_held-1", base: base, in: repo)
        await project.refreshGit()
        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        await project.agentCopies.runCleanup(plan)
        #expect(!disk.exists(copy))

        let other = disk.base.appending(path: "held", directoryHint: .isDirectory)
        try await disk.git("worktree", "prune", in: repo)
        let held = other.path(percentEncoded: false)
        try await disk.git("worktree", "add", "--quiet", held, "worktree-wf_held-1", in: repo)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(!(try await disk.git("branch", "--list", "worktree-wf_held-1", in: repo)).isEmpty)
    }

    @Test("The purge keeps a squashed copy's branch once main dropped the squash")
    func revertedSquashKeepsBranch() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let copy = try await squashedCopy(disk, project: project)
        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        await project.agentCopies.runCleanup(plan)
        #expect(!disk.exists(copy))

        try await disk.git("revert", "--no-edit", "--quiet", "HEAD", in: repo)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(!(try await disk.git("branch", "--list", "worktree-editor-fixes-test", in: repo)).isEmpty)
    }
}
