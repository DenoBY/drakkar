import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Edge cases of Delete, paths and layouts on real repositories.
@Suite("Worktree edge cases on disk", .serialized)
@MainActor
struct WorktreeEdgeCaseTests {
    /// Makes the trash entry `record` look deleted `seconds` earlier, as an entry an earlier run left.
    private func age(_ record: TrashedWorktree, by seconds: TimeInterval) throws {
        var older = record
        older.deletedAt = record.deletedAt.addingTimeInterval(-seconds)
        try older.encoded().write(to: record.recordFile)
    }

    // MARK: - Delete

    @Test("Work only in a nested copy's branch keeps that branch; a detached copy's commits need consent")
    func nestedCopyCommits() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        try disk.write("ws.txt", "ws\n", in: workspace.path)
        let head = try await disk.commitAll("ws", in: workspace.path)
        let copy = try await disk.addClaudeCopy("agent-c1", base: head, in: repo)
        try disk.write("c.txt", "c\n", in: copy)
        try await disk.commitAll("copy work", in: copy)
        await project.refreshGit()
        #expect(project.agentWorktrees(of: workspace).map(\.folderName) == ["agent-c1"])

        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.children.first?.uniqueCommits == 1)
        #expect(facts.outcome == .ready)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!disk.exists(copy) && !disk.exists(workspace.path))
        #expect(!(try await disk.git("branch", "--list", "worktree-agent-c1", in: repo)).isEmpty)
        guard case .deleted(let title, let detail, _, _, _) = review.notice else {
            Issue.record("expected a deleted notice, got \(String(describing: review.notice))")
            return
        }
        #expect(title.contains("a branch stays"))
        #expect(detail.contains("worktree-agent-c1"))
        // The workspace's own commit is not in main either: its branch stays too.
        #expect(detail.contains(workspace.folderName))

        // The same work on a detached HEAD has no branch to keep it.
        let second = try await disk.newWorkspace(in: project)
        let detached = second.path.appending(path: ".claude/worktrees/agent-c2", directoryHint: .isDirectory)
        try await disk.git(
            "worktree",
            "add",
            "--quiet",
            "--detach",
            detached.path(percentEncoded: false),
            in: second.path
        )
        try disk.write("c.txt", "c\n", in: detached)
        try await disk.commitAll("detached work", in: detached)
        await project.refreshGit()
        await review.finish.beginDelete(second)
        let secondFacts = try review.deleteDialog()
        guard case .needsConfirmation(let summary) = secondFacts.outcome else {
            Issue.record("expected the detached copy's commit to need consent")
            return
        }
        #expect(summary.entries.contains { $0.worktree.lastPathComponent == "agent-c2" && $0.lostCommits == 1 })
    }

    @Test("Delete of an agent's copy takes its merged drakkar/agent- branch even with branch deletion off")
    func copyBranchGoesWithCopy() async throws {
        let disk = try await DiskWorkspaces()
        var settings = Settings()
        settings.deleteBranchWhenMerged = false
        await disk.app.appSettings.save(settings)
        let repo = disk.repo()
        let project = await disk.open(repo)
        let copy = repo.appending(path: ".claude/worktrees/agent-d1", directoryHint: .isDirectory)
        let folder = copy.path(percentEncoded: false)
        try await disk.git("worktree", "add", "--quiet", "-b", "drakkar/agent-d1", folder, in: repo)
        await project.refreshGit()
        let model = try #require(project.agentWorktrees(of: project.main).first)

        let review = disk.center.store(for: project)
        await review.finish.beginDelete(model)
        let facts = try review.deleteDialog()
        #expect(facts.defaultChoice.deleteBranch == .ifMerged)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!disk.exists(copy))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.git("branch", "--list", "drakkar/agent-d1", in: repo).isEmpty)
    }

    @Test("A squash-merged workspace goes with its branch at the squashed tip")
    func squashMergeDeletes() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "squash")
        try disk.write("a.txt", "a\n", in: workspace.path)
        try await disk.commitAll("a", in: workspace.path)
        try disk.write("b.txt", "b\n", in: workspace.path)
        try await disk.commitAll("b", in: workspace.path)
        let review = disk.center.store(for: project)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.squash, deleteAfter: true)
        #expect(!disk.exists(workspace.path))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.git("branch", "--list", "feature/squash", in: repo).isEmpty)
        #expect(try await disk.git("log", "--format=%s", "-1", in: repo) != "initial")
    }

    @Test("A teardown failing at the purge keeps the folder in the trash; the sweep leaves it; Erase anyway clears it")
    func teardownFails() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let runs = disk.base.appending(path: "runs.txt")
        let teardown = "echo ran >> '\(runs.path(percentEncoded: false))'; echo broken >&2; exit 3"
        #expect(project.settings.saveWorkspaceSettings(setup: nil, teardown: teardown, copy: []))
        let workspace = try await disk.newWorkspace(in: project)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        #expect(!disk.exists(workspace.path))
        guard case .deleted(let title, let detail, let teardownFailed, _, let undo) = review.notice else {
            Issue.record("expected a deleted notice, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "\(workspace.name) deleted" && detail.isEmpty)
        #expect(!teardownFailed)
        #expect(undo?.teardownWaits == true)
        #expect(!disk.exists(runs))
        #expect(disk.app.teardownNotices.isEmpty)

        await disk.app.workspaceTrash.trash.purgeWaiting()
        // The purge's failure shows in the project's window, and Workspace settings lists it.
        let window = try #require(disk.app.appWindows.windows.first)
        let notice = try #require(disk.app.teardownNotices(in: window).first)
        #expect(notice.kind == .failed)
        #expect(notice.title == "\(workspace.name) · teardown failed")
        #expect(notice.detail == "Exited with code 3; the folder stays in the trash until teardown succeeds. broken")
        #expect(disk.app.workspaceTrash.failedTeardowns(of: repo).map(\.recordFile) == [notice.entry.recordFile])
        let failed = try #require(await disk.app.workspaceTrash.failedTeardowns().first)
        #expect(failed.failedTeardown?.result == .failed(status: 3))
        #expect(failed.failedTeardown?.output == "broken")
        #expect(disk.exists(failed.trashedFolder))
        #expect(try await !disk.git("branch", "--list", workspace.folderName, in: repo).isEmpty)
        let last = project.services.workspaceRuns.lastRemoved(in: PathKey.normalized(repo))
        #expect(last?.workspace == workspace.name && last?.run.result == .failed(status: 3))

        // The sweep neither erases it nor runs its teardown again, however old it is.
        try age(failed, by: 3600)
        await disk.app.workspaceTrash.trash.sweep(root: project.watch.worktreeLayout?.root, projects: [repo])
        #expect(disk.exists(failed.trashedFolder))
        #expect(try String(contentsOf: runs, encoding: .utf8) == "ran\n")

        // While the folder goes an activity says so and the entry's actions wait.
        let app = disk.app
        let (seen, saw) = AsyncStream<[String]>.makeStream()
        disk.removals.beforePurge.withLock { hook in
            hook = { saw.yield(await MainActor.run { app.activities.activities.map(\.title) }) }
        }
        let erased = try #require(await disk.app.workspaceTrash.eraseWithoutTeardown(failed))
        var titles = seen.makeAsyncIterator()
        #expect(await titles.next() == ["Erasing \(workspace.name)"])
        #expect(disk.app.activities.activities.isEmpty)
        #expect(!disk.app.workspaceTrash.isRunningTeardown(failed))
        #expect(erased.failures.isEmpty && erased.erased.map(\.recordFile) == [failed.recordFile])
        #expect(!disk.exists(failed.trashedFolder))
        #expect(disk.app.workspaceTrash.failedTeardowns(of: repo).isEmpty)
        #expect(await disk.app.workspaceTrash.failedTeardowns().isEmpty)
        let gone = try #require(disk.app.teardownNotices.first)
        #expect(disk.app.teardownNotices.count == 1 && gone.kind == .erased(tornDown: false))
        #expect(gone.title == "\(workspace.name) erased")
        #expect(gone.detail == "Teardown did not finish; what it cleans up is still there.")

        // The same entry again: the purge finds it gone and erases nothing, so nothing new says erased.
        let none = try #require(await disk.app.workspaceTrash.eraseWithoutTeardown(failed))
        #expect(none.erased.isEmpty && none.failures.isEmpty)
        #expect(disk.app.teardownNotices.map(\.id) == [gone.id])
        #expect(try String(contentsOf: runs, encoding: .utf8) == "ran\n")
        #expect(try await disk.git("branch", "--list", workspace.folderName, in: repo).isEmpty)
    }

    @Test("Run teardown again on a failed entry: once it passes, the entry goes")
    func teardownRunsAgain() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let fixed = disk.base.appending(path: "fixed")
        let teardown = "test -e '\(fixed.path(percentEncoded: false))'"
        #expect(project.settings.saveWorkspaceSettings(setup: nil, teardown: teardown, copy: []))
        let workspace = try await disk.newWorkspace(in: project)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        let failed = try #require(await disk.app.workspaceTrash.failedTeardowns().first)

        // Still broken: the same notice with the new run, the entry stays.
        let first = try #require(disk.app.teardownNotices.first)
        let still = try #require(await disk.app.workspaceTrash.runTeardownAgain(failed))
        #expect(still.failures.count == 1 && !disk.app.workspaceTrash.isRunningTeardown(failed))
        let again = try #require(disk.app.teardownNotices.first)
        #expect(disk.app.teardownNotices.count == 1 && again.kind == .failed && again.id != first.id)
        #expect(again.entry.failedTeardown?.started ?? .distantPast > first.entry.failedTeardown?.started ?? .now)
        #expect(disk.app.workspaceTrash.failedTeardowns(of: repo).count == 1)

        try disk.write("fixed", "", in: disk.base)
        let passed = try #require(await disk.app.workspaceTrash.runTeardownAgain(failed))
        #expect(passed.failures.isEmpty && passed.teardowns.map(\.run.result) == [.succeeded])
        #expect(!disk.exists(failed.trashedFolder))
        #expect(disk.app.workspaceTrash.failedTeardowns(of: repo).isEmpty)
        #expect(disk.app.teardownNotices.map(\.kind) == [.erased(tornDown: true)])
        #expect(disk.app.teardownNotices.first?.detail == "Teardown finished.")
        #expect(await disk.app.workspaceTrash.failedTeardowns().isEmpty)
        #expect(project.services.workspaceRuns.lastRemoved(in: PathKey.normalized(repo))?.run.succeeded == true)
    }

    @Test("A teardown that fails at a purge the host starts by itself, its Undo over, shows the same notice")
    func sweepShowsFailure() async throws {
        let disk = try await DiskWorkspaces()
        // The window follows what the host tells of its trash from its start.
        await disk.app.start(launchDirectory: nil)
        let repo = disk.repo()
        let project = await disk.open(repo)
        #expect(project.settings.saveWorkspaceSettings(setup: nil, teardown: "echo gone >&2; exit 1", copy: []))
        let workspace = try await disk.newWorkspace(in: project)
        let review = disk.center.store(for: project)
        // No Undo waits for it: the host's keeper of the trash purges it at once, by itself.
        disk.app.trashUndoWindow = .zero
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        guard case .deleted = review.notice else {
            Issue.record("expected a deleted notice, got \(String(describing: review.notice))")
            return
        }
        #expect(await eventually { disk.app.teardownNotices.first != nil })
        let notice = try #require(disk.app.teardownNotices.first)
        #expect(notice.kind == .failed && notice.name == workspace.name)
        #expect(notice.detail.hasSuffix("until teardown succeeds. gone"))
    }

    @Test("A failed teardown shows in the window of its project; closed, it stays an unsolved problem")
    func failureWaitsForItsProject() async throws {
        let disk = try await DiskWorkspaces(repositories: ["repo", "other"])
        let repo = disk.repo()
        let project = await disk.open(repo)
        let first = try #require(disk.app.appWindows.window(of: project))
        let second = WindowModel(frame: nil)
        disk.app.appWindows.windows.append(second)
        await disk.app.open(disk.repo("other"), in: second)
        #expect(project.settings.saveWorkspaceSettings(setup: nil, teardown: "exit 1", copy: []))
        let workspace = try await disk.newWorkspace(in: project)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(disk.app.teardownNotices(in: first).map(\.kind) == [.failed])
        #expect(disk.app.teardownNotices(in: second).isEmpty)

        disk.app.appWindows.closeProject(project)
        #expect(disk.app.teardownNotices(in: second).isEmpty)
        let problems = disk.app.noticeCenter.problems.compactMap { problem in
            if case .teardownFailed(let entry) = problem { entry.workspaceName } else { nil }
        }
        #expect(problems == [workspace.name])
    }

    @Test("A read of the trash an erase overtook does not bring the erased entry back to Workspace settings")
    func staleReadOfFailures() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        #expect(project.settings.saveWorkspaceSettings(setup: nil, teardown: "exit 1", copy: []))
        let workspace = try await disk.newWorkspace(in: project)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        let failed = try #require(disk.app.workspaceTrash.failedTeardowns(of: repo).first)

        let (reached, reach) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        disk.removals.afterTrashRead.withLock { hook in
            hook = {
                reach.yield()
                for await _ in released { break }
            }
        }
        let read = Task { await disk.app.workspaceTrash.failedTeardowns() }
        for await _ in reached { break }
        #expect(await disk.app.workspaceTrash.eraseWithoutTeardown(failed) != nil)
        #expect(disk.app.workspaceTrash.failedTeardowns(of: repo).isEmpty)
        release.yield()
        // The read saw the entry before the erase; the list keeps what the erase left.
        #expect(await read.value.map(\.recordFile) == [failed.recordFile])
        #expect(disk.app.workspaceTrash.failedTeardowns(of: repo).isEmpty)
    }

    @Test("Undo before the purge: the teardown never runs")
    func undoSkipsTeardown() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let mark = disk.base.appending(path: "teardown.txt")
        let teardown = "touch '\(mark.path(percentEncoded: false))'"
        #expect(project.settings.saveWorkspaceSettings(setup: nil, teardown: teardown, copy: []))
        let workspace = try await disk.newWorkspace(in: project)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        guard case .deleted(_, _, _, _, let undo) = review.notice else {
            Issue.record("expected a deleted notice, got \(String(describing: review.notice))")
            return
        }
        await review.finish.undoDelete(try #require(undo))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(disk.exists(workspace.path))
        #expect(!disk.exists(mark))
        #expect(project.services.workspaceRuns.lastRemoved(in: PathKey.normalized(repo)) == nil)
    }

    @Test("A process working in the folder needs a confirmation; then the folder goes")
    func processInside() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        for tab in project.tabs(for: workspace) { project.tabState.removeTab(tab) }
        let sleeper = try await disk.startProcess(in: workspace.path)
        defer { disk.stopProcess(sleeper) }
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.removed.busy.contains { if case .process(let pid, _) = $0 { pid == sleeper } else { false } })
        guard case .needsConfirmation(let summary) = facts.outcome else {
            Issue.record("expected a confirmation for the process")
            return
        }
        #expect(summary.isBusy)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(disk.exists(workspace.path))
        var choice = facts.defaultChoice
        choice.confirmedBusy = true
        await review.finish.runDelete(choice: choice)
        #expect(!disk.exists(workspace.path))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.listedWorktrees(in: repo).count == 1)
    }

    @Test("A process Drakkar started in the folder, as a tab's shell or a setup, is not a reason to ask")
    func ownProcessInside() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        // Without a tab nothing tells the process apart but its parent.
        for tab in project.tabs(for: workspace) { project.tabState.removeTab(tab) }
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["300"]
        child.currentDirectoryURL = workspace.path
        try child.run()
        defer { child.terminate() }
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(!facts.removed.busy.contains { if case .process = $0 { true } else { false } })
        #expect(facts.outcome == .ready)
    }

    @Test("A process started outside Drakkar in a workspace with a Drakkar tab still needs a confirmation")
    func outsideProcessWithTab() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        #expect(!project.tabs(for: workspace).isEmpty)
        let server = try await disk.startProcess(in: workspace.path)
        defer { disk.stopProcess(server) }
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.removed.busy.contains { if case .process(let pid, _) = $0 { pid == server } else { false } })
        #expect(facts.outcome != .ready)
    }

    @Test("Claude Code run as its version file in a workspace's tab is no reason to ask; a program left there is named")
    func installedClaudeInTab() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        #expect(!project.tabs(for: workspace).isEmpty)
        let claude = try await disk.startInstalledClaude(in: workspace.path)
        defer { claude.terminate() }
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.removed.busy.isEmpty)
        #expect(facts.outcome == .ready)

        let node = try await disk.startProcess(in: workspace.path, named: "node")
        defer { disk.stopProcess(node) }
        await review.finish.beginDelete(workspace)
        let busy = try review.deleteDialog()
        #expect(busy.removed.busy == [.process(pid: node, name: "node")])
        #expect(busy.outcome != .ready)
    }

    @Test("A nested copy whose folder is gone goes with the workspace, git's entry for it too")
    func goneNestedCopy() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        let nested = workspace.path.appending(path: ".claude/worktrees/agent-g", directoryHint: .isDirectory)
        try await disk.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "worktree-agent-g",
            nested.path(percentEncoded: false),
            in: workspace.path
        )
        try FileManager.default.removeItem(at: nested)
        await project.refreshGit()
        #expect(project.externalWorktrees.isEmpty)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.children.map(\.name) == ["agent-g"])
        #expect(facts.children.first?.isMissing == true)
        #expect(facts.outcome == .ready)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!disk.exists(workspace.path))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.listedWorktrees(in: repo).count == 1)
        #expect(disk.gitdirEntries(in: repo).isEmpty)
    }

    @Test("New work between opening Delete and confirming it stops the removal and shows the new state")
    func changedSinceDialog() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.outcome == .ready)
        try disk.write("late.txt", "late\n", in: workspace.path)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(disk.exists(workspace.path.appending(path: "late.txt")))
        #expect(try review.deleteDialog().uncommitted == ["late.txt"])
        guard case .failure(let title, let detail) = review.notice else {
            Issue.record("expected a failure notice")
            return
        }
        #expect(title.contains("it changed"))
        #expect(detail.contains("late.txt"))
    }

    @Test("Copies nested two deep go deepest first; both are listed under the workspace")
    func copyInsideCopy() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        let outer = workspace.path.appending(path: ".claude/worktrees/agent-o", directoryHint: .isDirectory)
        try await disk.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "worktree-agent-o",
            outer.path(percentEncoded: false),
            in: workspace.path
        )
        let inner = outer.appending(path: ".claude/worktrees/agent-i", directoryHint: .isDirectory)
        try await disk.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "worktree-agent-i",
            inner.path(percentEncoded: false),
            in: outer
        )
        await project.refreshGit()
        #expect(project.agentWorktrees(of: workspace).map(\.folderName).sorted() == ["agent-i", "agent-o"])
        let innerModel = try #require(project.agentWorktrees(of: workspace).first { $0.folderName == "agent-i" })
        // Shown under the workspace the outer copy belongs to.
        #expect(PathKey.normalized(try #require(innerModel.parentPath)) == PathKey.normalized(workspace.path))
        #expect(project.gitState.uncommittedCount == 0)

        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.children.map(\.name) == ["agent-i", "agent-o"])
        #expect(facts.removed.uncommitted.isEmpty)
        #expect(facts.outcome == .ready)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!disk.exists(workspace.path))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.listedWorktrees(in: repo).count == 1)
        #expect(disk.gitdirEntries(in: repo).isEmpty)
    }

    // MARK: - Claude copy parents

    @Test("A Claude copy in main finds its workspace by the lock's session, keeps it, and falls back to main")
    func claudeParentLearned() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let first = try await disk.newWorkspace(in: project)
        let second = try await disk.newWorkspace(in: project)
        let head = try await disk.git("rev-parse", "HEAD", in: first.path)
        #expect(try await disk.git("rev-parse", "HEAD", in: second.path) == head)

        // Both workspaces sit at the copy's base: CLAUDE_BASE alone cannot tell, so the copy stays under main.
        let ambiguous = try await disk.addClaudeCopy("agent-p0", base: head, in: repo)
        let copy = try await disk.addClaudeCopy("agent-p1", base: head, in: repo)
        await project.refreshGit()
        #expect(project.agentWorktrees(of: project.main).map(\.folderName).sorted() == ["agent-p0", "agent-p1"])

        let claude = try await disk.startProcess(in: disk.base)
        let start = try await disk.startTime(of: claude)
        try await disk.lockAsClaude(copy, pid: claude, start: start, in: repo)
        try disk.writeSession(pid: claude, cwd: second.path.appending(path: "src"), start: start)
        await project.refreshGit()
        #expect(project.agentWorktrees(of: second).map(\.folderName) == ["agent-p1"])

        disk.stopProcess(claude)
        try FileManager.default.removeItem(at: disk.claudeHome.sessions)
        await project.refreshGit()
        #expect(project.agentWorktrees(of: second).map(\.folderName) == ["agent-p1"])
        #expect(project.agentWorktrees(of: project.main).map(\.folderName) == ["agent-p0"])
        await project.worktrees.refreshBusy()
        #expect(project.agentWorktrees(of: second).first?.copyState == .clean)
        _ = ambiguous
    }

    // MARK: - Paths and layouts

    @Test("Spaces and non-ASCII in the repository and the Location work through create, copies and delete")
    func unusualPaths() async throws {
        let disk = try await DiskWorkspaces(repositories: ["My Repo é"])
        let repo = disk.repo("My Repo é")
        var settings = Settings()
        settings.worktreesFolder = disk.base.appending(path: "Wörk trees/Тест").path(percentEncoded: false)
        await disk.app.appSettings.save(settings)
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "Ünïcode")
        #expect(workspace.branch == "feature/unicode")
        #expect(workspace.path.path(percentEncoded: false).contains("Wörk trees/Тест/My-Repo-"))
        #expect(workspace.kind == .workspace)
        try disk.write("é.txt", "é\n", in: workspace.path)
        let head = try await disk.commitAll("é", in: workspace.path)
        let copy = try await disk.addClaudeCopy("agent-ü", base: head, in: repo)
        try disk.write("ü.txt", "ü\n", in: copy)
        await project.refreshGit()
        #expect(project.agentWorktrees(of: workspace).map(\.folderName) == ["agent-ü"])
        #expect(project.gitState.uncommittedCount == 0)

        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        await review.finish.runDelete(choice: choice)
        #expect(!disk.exists(workspace.path) && !disk.exists(copy))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(disk.gitdirEntries(in: repo).isEmpty)
    }

    @Test("A project opened through /var instead of /private/var sees and deletes its worktrees")
    func symlinkedProjectPath() async throws {
        let disk = try await DiskWorkspaces()
        let real = disk.repo().path(percentEncoded: false)
        try #require(real.hasPrefix("/private/"))
        let linked = URL(filePath: String(real.dropFirst("/private".count)), directoryHint: .isDirectory)
        let project = await disk.open(linked)
        let workspace = try await disk.newWorkspace(in: project)
        let head = try await disk.git("rev-parse", "HEAD", in: workspace.path)
        let copy = try await disk.addClaudeCopy("agent-s", base: head, in: disk.repo())
        try disk.write("s.txt", "s\n", in: copy)
        let second = try await disk.newWorkspace(in: project)
        await project.refreshGit()
        #expect(project.workspaces.count == 2)
        #expect(project.gitState.uncommittedCount == 0)
        #expect(project.agentWorktrees(of: project.main).map(\.folderName) == ["agent-s"])
        _ = second

        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        #expect(!disk.exists(workspace.path))
        #expect(disk.exists(copy))
        project.tabState.open(second)
        try FileManager.default.removeItem(at: second.path)
        await project.refreshGit()
        #expect(second.availability == .missing)
        await project.worktrees.forgetMissing(second)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(disk.gitdirEntries(in: disk.repo()) == ["agent-s"])
    }

    @Test("Two repositories with the same folder name get different workspace folders")
    func sameFolderName() async throws {
        let disk = try await DiskWorkspaces(repositories: ["a/app", "b/app"])
        let first = await disk.open(disk.repo("a/app"))
        let second = await disk.open(disk.repo("b/app"))
        let one = try await disk.newWorkspace(in: first)
        let two = try await disk.newWorkspace(in: second)
        #expect(one.folderName == "ws-1" && two.folderName == "ws-1")
        let keyOne = one.path.deletingLastPathComponent().lastPathComponent
        let keyTwo = two.path.deletingLastPathComponent().lastPathComponent
        #expect(keyOne.hasPrefix("app-") && keyTwo.hasPrefix("app-"))
        #expect(keyOne != keyTwo)
        #expect(first.workspaces.count == 1 && second.workspaces.count == 1)
    }

    @Test("A Location inside the repository keeps workspaces there, out of the main checkout's status")
    func locationInsideRepository() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        var settings = Settings()
        settings.worktreesFolder = ".worktrees"
        await disk.app.appSettings.save(settings)
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        #expect(PathKey.normalized(workspace.path) == PathKey.normalized(repo.appending(path: ".worktrees/ws-1")))
        await project.refreshGit()
        #expect(project.gitState.uncommittedCount == 0)
        // Drakkar's marker makes it a workspace wherever it lies.
        #expect(workspace.kind == .workspace)
    }

    // Only a git that makes such worktrees reads them: older ones refuse the `relativeWorktrees`
    // extension git 2.48 sets, so a folder written by hand would test nothing real. On a Mac with an older
    // one, `brew upgrade git` makes this run.
    @Test(
        "Relative gitdir worktrees are read like absolute ones",
        .enabled(if: DiskGit.supportsRelativePaths, "needs git 2.48+ for worktree add --relative-paths")
    )
    func relativeWorktrees() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let elsewhere = disk.base.appending(path: "rel", directoryHint: .isDirectory)
        try await disk.git(
            "worktree",
            "add",
            "--relative-paths",
            "--quiet",
            "-b",
            "rel",
            elsewhere.path(percentEncoded: false),
            in: repo
        )
        let project = await disk.open(repo)
        #expect(project.externalWorktrees.map(\.folderName) == ["rel"])
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(try #require(project.externalWorktrees.first))
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        #expect(!disk.exists(elsewhere))
    }
}

/// What the installed git can do.
nonisolated enum DiskGit {
    /// `git worktree add --relative-paths` came with git 2.48.
    static let supportsRelativePaths: Bool = {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["git", "--version"]
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        let text = String(bytes: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let numbers = text.split(separator: " ").last?.split(separator: ".").compactMap { Int($0) } ?? []
        guard numbers.count >= 2 else { return false }
        return numbers[0] > 2 || (numbers[0] == 2 && numbers[1] >= 48)
    }()
}
