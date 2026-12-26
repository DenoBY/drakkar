import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

nonisolated private let claude = AgentWorktreeOwner(
    agent: "claude",
    displayName: "Claude",
    isDisposable: true,
    locksCopies: true
)
nonisolated private let codex = AgentWorktreeOwner(agent: "codex", displayName: "Codex")

extension Harness {
    /// The folder of workspace `name` in the fake repository.
    func workspacePath(_ name: String) -> URL {
        root.appending(path: ".worktrees/\(name)", directoryHint: .isDirectory)
    }

    /// Adds an agent's copy to the inventory and returns its path.
    @discardableResult
    func addAgentCopy(
        _ name: String,
        parent: URL,
        owner: AgentWorktreeOwner = claude,
        lock: WorktreeLock? = nil,
        marker: DrakkarWorktreeMarker? = nil
    ) -> URL {
        let path = root.appending(path: ".claude/worktrees/\(name)", directoryHint: .isDirectory)
        let entry = ClassifiedWorktree(
            worktree: Worktree(path: path, head: "def", branch: "worktree-\(name)"),
            kind: .agent(owner),
            parent: parent,
            lock: lock,
            marker: marker
        )
        inventory.extraEntries.withLock { $0.append(entry) }
        return path
    }
}

@Suite("Worktree lists")
@MainActor
struct WorktreeListTests {
    @Test("A merged workspace stays merged when its folder goes while the merge is looked at again")
    func mergedWorkspaceGoesMeanwhile() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let folder = workspace.path.lastPathComponent
        harness.git.repository.withLock { $0.heads[folder] = "tip" }
        workspace.markMerged(tip: "tip", commit: "merge")
        harness.git.folderDeletedAfterStatus.withLock { $0 = folder }
        await project.removals.forgetMergeIfMoved(workspace)
        #expect(workspace.isMerged)
    }

    @Test("Agents' copies are grouped under the main checkout or the workspace they were made for")
    func agentCopiesByParent() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        harness.addAgentCopy("agent-a", parent: harness.root)
        harness.addAgentCopy("agent-b", parent: harness.workspacePath("ws-1"))
        let project = await harness.open()
        let workspace = project.workspaces.first
        #expect(project.workspaces.map(\.folderName) == ["ws-1"])
        #expect(project.agentWorktrees(of: project.main).map(\.folderName) == ["agent-a"])
        #expect(workspace.map { project.agentWorktrees(of: $0).map(\.folderName) } == ["agent-b"])
        let copy = project.agentWorktrees(of: project.main).first
        #expect(copy?.ownerName == "Claude")
        #expect(copy?.isDisposable == true)
        #expect(copy?.parentPath == project.main.path)
        #expect(copy?.additions == 5)
        #expect(copy?.copyState == .unmerged(additions: 5, deletions: 2))
    }

    @Test("A copy nested in another agent's copy shows under that copy's parent")
    func nestedAgentCopy() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let outer = harness.addAgentCopy("agent-a", parent: harness.workspacePath("ws-1"))
        harness.addAgentCopy("agent-b", parent: outer)
        let project = await harness.open()
        let workspace = project.workspaces[0]
        #expect(project.agentWorktrees(of: workspace).map(\.folderName) == ["agent-a", "agent-b"])
    }

    @Test("A refresh that read the list before a newer one does not put its older list back")
    func olderRefreshLosesToNewer() async {
        let harness = Harness(repository: FakeRepository())
        let project = await harness.open()
        harness.inventory.slowRead.holdNext()
        let older = Task { await project.refreshGit() }
        #expect(await eventually { harness.inventory.slowRead.isHolding })
        harness.addAgentCopy("agent-a", parent: harness.root)
        await project.refreshGit()
        #expect(project.agentWorktrees(of: project.main).map(\.folderName) == ["agent-a"])

        harness.inventory.slowRead.release()
        await older.value
        #expect(project.agentWorktrees(of: project.main).map(\.folderName) == ["agent-a"])
    }

    @Test("Worktrees that are neither the project's nor its agents' are listed as external")
    func externalList() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        #expect(project.externalWorktrees.map(\.folderName) == ["other"])
        #expect(project.externalWorktrees.first?.kind == .external)
        #expect(project.workspace(at: URL(filePath: "/elsewhere/other/", directoryHint: .isDirectory)) != nil)
    }

    @Test("The main checkout's counts leave out worktrees nested in it")
    func mainStatusExcludesNested() async {
        let repository = FakeRepository(changes: 1, untracked: [".claude/worktrees/agent-a/", "notes.txt"])
        let harness = Harness(repository: repository)
        harness.inventory.nested.withLock { $0[harness.root] = [".claude/worktrees/agent-a"] }
        let project = await harness.open()
        #expect(project.gitState.uncommittedCount == 2)
        #expect(project.gitState.trackedChangeCount == 1)
    }
}

@Suite("Missing workspaces")
@MainActor
struct MissingWorkspaceTests {
    @Test("A workspace whose folder is gone keeps its tabs and turns missing; it comes back with its folder")
    func missingKeepsTabs() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        let workspace = project.workspaces[0]
        project.tabState.open(workspace)
        #expect(project.tabs(for: workspace).count == 1)

        harness.inventory.goneWorkspaces.withLock { $0 = ["ws-1"] }
        await project.refreshGit()
        #expect(project.workspaces.first === workspace)
        #expect(workspace.availability == .missing)
        #expect(project.tabs(for: workspace).count == 1)

        harness.inventory.goneWorkspaces.withLock { $0 = [] }
        await project.refreshGit()
        #expect(workspace.availability == .present)
    }

    @Test("A workspace git stops listing stays missing with its tabs; without tabs it leaves the list")
    func unlistedWorkspace() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1", "ws-2"]))
        let project = await harness.open()
        let kept = project.workspaces[0]
        project.tabState.open(kept)

        harness.git.repository.withLock { $0.workspaces = [] }
        await project.refreshGit()
        #expect(project.workspaces.map(\.folderName) == ["ws-1"])
        #expect(kept.availability == .missing)
        #expect(project.tabs(for: kept).count == 1)
    }

    @Test("A workspace that leaves the list while being renamed closes its rename field; another's stays")
    func renameEndsWithWorkspace() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1", "ws-2"]))
        let project = await harness.open()
        let kept = project.workspaces[0]
        project.viewState.beginRename(.workspace(project.workspaces[1].path))
        harness.git.repository.withLock { $0.workspaces = ["ws-1"] }
        await project.refreshGit()
        #expect(project.viewState.renaming == nil)

        project.viewState.beginRename(.workspace(kept.path))
        harness.git.repository.withLock { $0.workspaces = ["ws-1", "ws-3"] }
        await project.refreshGit()
        #expect(project.viewState.renaming == .workspace(kept.path))
    }

    @Test("Forget closes the tabs, drops git's entry by its gitdir and removes the row")
    func forgetDropsEntry() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let gitdir = harness.root.appending(path: ".git/worktrees/ws-1", directoryHint: .isDirectory)
        harness.inventory.gitdirs.withLock { $0[harness.workspacePath("ws-1")] = gitdir }
        let project = await harness.open()
        let workspace = project.workspaces[0]
        project.tabState.open(workspace)
        harness.inventory.goneWorkspaces.withLock { $0 = ["ws-1"] }
        await project.refreshGit()

        await project.worktrees.forgetMissing(workspace)
        #expect(harness.entries.dropped.withLock { $0 } == [gitdir])
        #expect(project.workspaces.isEmpty)
        #expect(project.tabs(for: workspace).isEmpty)
    }

    @Test("Forget keeps the row when git's entry points to a folder that is there again")
    func forgetRefusedWhenFolderBack() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        harness.inventory.gitdirs.withLock {
            $0[harness.workspacePath("ws-1")] = harness.root.appending(path: ".git/worktrees/ws-1/")
        }
        let project = await harness.open()
        let workspace = project.workspaces[0]
        project.tabState.open(workspace)
        harness.inventory.goneWorkspaces.withLock { $0 = ["ws-1"] }
        await project.refreshGit()
        harness.entries.failure.withLock { $0 = .worktreeExists(path: "/x") }

        await project.worktrees.forgetMissing(workspace)
        #expect(project.workspaces.count == 1)
        #expect(project.tabs(for: workspace).count == 1)
        guard case .failure = project.notice else {
            Issue.record("expected a notice")
            return
        }
    }

    @Test("Forget asks with the close dialog while an agent works; Cancel keeps the row, Stop forgets it")
    func forgetAsksWhenBusy() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        let workspace = project.workspaces[0]
        project.tabState.open(workspace)
        guard let tab = project.tabState.tab(for: workspace), let pane = tab.agentPane else {
            Issue.record("expected a claude tab")
            return
        }
        #expect(await eventually { pane.command != nil })
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        harness.inventory.goneWorkspaces.withLock { $0 = ["ws-1"] }
        await project.refreshGit()

        project.worktrees.requestForget(workspace)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [tab.id], forgetting: workspace.path)))
        project.tabState.answerClose(.cancel)
        #expect(project.workspaces.count == 1)

        project.worktrees.requestForget(workspace)
        project.tabState.answerClose(.stop)
        #expect(await eventually { project.workspaces.isEmpty })
        #expect(project.tabs(for: workspace).isEmpty)
    }

    @Test("A Forget question whose busy tabs all close by themselves forgets the copy")
    func forgetAfterBusyTabsClosed() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        let workspace = project.workspaces[0]
        project.tabState.open(workspace)
        guard let tab = project.tabState.tab(for: workspace), let pane = tab.agentPane else {
            Issue.record("expected a claude tab")
            return
        }
        #expect(await eventually { pane.command != nil })
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        harness.inventory.goneWorkspaces.withLock { $0 = ["ws-1"] }
        await project.refreshGit()

        project.worktrees.requestForget(workspace)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [tab.id], forgetting: workspace.path)))
        project.tabState.removeTab(tab)
        #expect(project.dialog == nil)
        #expect(await eventually { project.workspaces.isEmpty })
    }

    @Test("Forget does nothing to a workspace that is present")
    func forgetIgnoresPresent() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        await project.worktrees.forgetMissing(project.workspaces[0])
        #expect(project.workspaces.count == 1)
        #expect(harness.entries.dropped.withLock { $0 }.isEmpty)
    }
}

@Suite("Busy agents' copies")
@MainActor
struct BusyCopyTests {
    @Test("Busy reasons come from the occupancy check plus Drakkar's own tabs")
    func refreshBusy() async {
        let harness = Harness()
        let working = harness.addAgentCopy("agent-a", parent: harness.root)
        let tabbed = harness.addAgentCopy("agent-b", parent: harness.root)
        harness.occupancy.reasons.withLock { $0[working] = [.agentLock(agent: .claude, alive: true)] }
        let project = await harness.open()
        let copies = project.agentWorktrees(of: project.main)
        // The refresh that listed the copies checked them.
        #expect(copies.map(\.busyReasons) == [[.agentLock(agent: .claude, alive: true)], []])
        project.tabState.addTab(in: tabbed, kind: .shell, start: nil)

        await project.worktrees.refreshBusy()
        #expect(copies[0].busyReasons == [.agentLock(agent: .claude, alive: true)])
        #expect(copies[1].busyReasons == [.drakkarTab])
        #expect(copies.allSatisfy { $0.isBusy })
        #expect(copies[0].copyState == .working)
        #expect(copies[0].uncommittedCount == 2)
        #expect(harness.occupancy.asked.withLock { $0 }.first?.contains(URL(filePath: "/elsewhere/other/")) == true)
    }

    @Test("A copy kept working by a process stops working once it exits; only that copy is checked again")
    func exitedProcessFreesCopy() async {
        let harness = Harness()
        let copy = harness.addAgentCopy("agent-a", parent: harness.root)
        let other = harness.addAgentCopy("agent-b", parent: harness.root)
        harness.occupancy.reasons.withLock {
            $0[copy] = [.process(pid: 4242, name: "swiftpm-testing-helper")]
            $0[other] = [.process(pid: 5151, name: "swift-build")]
        }
        harness.store.agentRuns.busyProcessCheckInterval = .milliseconds(10)
        let project = await harness.open()
        let models = project.agentWorktrees(of: project.main)
        // The refresh that listed the copies checked them.
        #expect(models.allSatisfy { $0.copyState == .working })
        let askedBefore = harness.occupancy.asked.withLock { $0.count }

        // Killed: nothing tells Drakkar but the process being gone.
        harness.occupancy.reasons.withLock { $0[copy] = [] }
        harness.occupancy.exited.withLock { $0 = [4242] }
        #expect(await eventually { models[0].copyState != .working })
        #expect(models[1].copyState == .working)
        let asked = harness.occupancy.asked.withLock { Array($0.dropFirst(askedBefore)) }
        #expect(asked == [[copy]])
        #expect(project.agentCopies.busyProcessWatch != nil)

        harness.occupancy.reasons.withLock { $0[other] = [] }
        harness.occupancy.exited.withLock { _ = $0.insert(5151) }
        #expect(await eventually { project.agentCopies.busyProcessWatch == nil })
        #expect(models[1].copyState != .working)
    }

    @Test("A copy that still names a process found gone is checked again for it once, not on every round")
    func goneProcessCheckedOnce() async throws {
        let harness = Harness()
        let copy = harness.addAgentCopy("agent-a", parent: harness.root)
        harness.occupancy.reasons.withLock { $0[copy] = [.process(pid: 4242, name: "sleep")] }
        harness.store.agentRuns.busyProcessCheckInterval = .milliseconds(10)
        let project = await harness.open()
        let askedBefore = harness.occupancy.asked.withLock { $0.count }

        // The pid is gone, yet the check still reports it, as for a copy whose reasons went stale.
        harness.occupancy.exited.withLock { $0 = [4242] }
        #expect(await eventually { project.agentCopies.busyProcessWatch == nil })
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.occupancy.asked.withLock { $0.count } == askedBefore + 1)
    }
}

@Suite("Agent copy state")
struct AgentCopyStateTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var owner: AgentWorktreeOwner
        var busy: [BusyReason]?
        var work: CopyWork
        var expected: AgentCopyState
        var testDescription: String { "\(owner.agent) \(String(describing: busy)) → \(expected)" }
    }

    private nonisolated static let work = CopyWork(uncommitted: 1, uniqueCommits: 2, additions: 24, deletions: 3)
    private nonisolated static let none = CopyWork(uncommitted: 0, uniqueCommits: 0)
    private nonisolated static let agentFilesOnly = CopyWork(
        uncommitted: 0,
        uniqueCommits: 0,
        agentFileEdits: .files(["CLAUDE.md"])
    )

    nonisolated static let cases: [Case] = [
        Case(owner: claude, busy: [.agentLock(agent: .claude, alive: true)], work: none, expected: .working),
        Case(owner: codex, busy: [.process(pid: 1, name: "node")], work: work, expected: .working),
        Case(owner: claude, busy: [.drakkarTab], work: none, expected: .working),
        Case(owner: claude, busy: [.agentLock(agent: .claude, alive: false)], work: work, expected: .abandoned),
        Case(owner: claude, busy: [.agentLock(agent: .claude, alive: false)], work: none, expected: .clean),
        Case(owner: claude, busy: [], work: work, expected: .unmerged(additions: 24, deletions: 3)),
        Case(owner: claude, busy: nil, work: work, expected: .unmerged(additions: 24, deletions: 3)),
        Case(owner: codex, busy: nil, work: work, expected: .unmerged(additions: 24, deletions: 3)),
        Case(owner: codex, busy: [], work: work, expected: .noAgentRunning),
        Case(owner: codex, busy: [.foreignLock(reason: "codex")], work: work, expected: .noAgentRunning),
        Case(owner: codex, busy: [], work: none, expected: .clean),
        Case(owner: claude, busy: nil, work: CopyWork(), expected: .clean),
        Case(owner: claude, busy: [], work: agentFilesOnly, expected: .unmerged(additions: 0, deletions: 0)),
        Case(
            owner: claude,
            busy: [],
            work: CopyWork(
                uncommitted: 0,
                uniqueCommits: 0,
                commitsAhead: 1,
                changesInParent: true,
                agentFileEdits: .unreadable
            ),
            expected: .unmerged(additions: 0, deletions: 0)
        ),
    ]

    @Test("The state follows activity first, then the work left", arguments: cases)
    func derive(_ item: Case) {
        #expect(AgentCopyState(owner: item.owner, busy: item.busy, work: item.work) == item.expected)
    }

    @Test("Agent-file edits are all a copy holds only when no code keeps it")
    func holdsOnlyAgentFiles() {
        #expect(Self.agentFilesOnly.holdsOnlyAgentFiles)
        let two = AgentFileEdits.files(["CLAUDE.md", ".claude/skills/build/SKILL.md"])
        #expect(CopyWork(commitsAhead: 1, changesInParent: true, agentFileEdits: two).holdsOnlyAgentFiles)
        #expect(!CopyWork(uncommitted: 1, agentFileEdits: two).holdsOnlyAgentFiles)
        #expect(!CopyWork(agentFileEdits: two, additions: 5, deletions: 1).holdsOnlyAgentFiles)
        #expect(!CopyWork(uniqueCommits: 1, agentFileEdits: two).holdsOnlyAgentFiles)
        #expect(!Self.none.holdsOnlyAgentFiles)
        // Files that could not be read keep the copy, but name nothing: the row says unmerged.
        let unread = CopyWork(uncommitted: 0, uniqueCommits: 0, agentFileEdits: .unreadable)
        #expect(unread.exists && !unread.holdsOnlyAgentFiles)
    }

    @Test("No clean agent worktrees names agent files not carried after the code, or alone; without them as before")
    @MainActor
    func whyStaying() {
        func why(_ additions: Int, _ deletions: Int, uncommitted: Int = 0, commits: Int = 0, agentFiles: Int?)
            -> String
        {
            let reason = StayingCopy.Reason.work(
                additions: additions,
                deletions: deletions,
                uncommitted: uncommitted,
                commits: commits,
                agentFiles: agentFiles.map { count in .files((0..<count).map { "f\($0)" }) } ?? .unreadable
            )
            return AgentCopies.whyStaying([StayingCopy(name: "agent-a19", reason: reason)], parentBranch: "main")
        }
        #expect(why(0, 0, agentFiles: 2) == "agent-a19: 2 synced files not carried to main.")
        #expect(why(0, 0, agentFiles: 1) == "agent-a19: 1 synced file not carried to main.")
        #expect(
            why(5, 1, uncommitted: 1, agentFiles: 2) == "agent-a19: 1 uncommitted file and 2 synced files not carried."
        )
        #expect(
            why(0, 0, commits: 2, agentFiles: 1) == "agent-a19: 2 commits not in main and 1 synced file not carried."
        )
        #expect(why(5, 1, agentFiles: 2) == "agent-a19: +5 −1 not in main and 2 synced files not carried.")
        #expect(why(5, 1, uncommitted: 1, agentFiles: 0) == "agent-a19: 1 uncommitted file.")
        #expect(why(0, 0, commits: 2, agentFiles: 0) == "agent-a19: 2 commits not in main.")
        #expect(why(0, 0, agentFiles: 0) == "agent-a19: +0 −0 not in main.")
        #expect(why(0, 0, agentFiles: nil) == "agent-a19: its synced files could not be read.")
        #expect(
            why(0, 0, uncommitted: 2, agentFiles: nil)
                == "agent-a19: 2 uncommitted files; its synced files could not be read."
        )
    }

    @Test("A closed row shows working first, then abandoned, then unmerged")
    func rollup() {
        let unmerged = AgentCopyState.unmerged(additions: 1, deletions: 0)
        #expect(AgentCopyState.rollup([.clean, unmerged, .abandoned]) == .abandoned)
        #expect(AgentCopyState.rollup([.noAgentRunning, unmerged, .working]) == .working)
        #expect(AgentCopyState.rollup([.clean, .noAgentRunning, unmerged]) == unmerged)
        #expect(AgentCopyState.rollup([]) == nil)
    }
}

@Suite("Worktree event filter")
struct WorktreeEventFilterTests {
    private let filter = WorktreeEventFilter(
        ignoring: ["/repo/.claude/worktrees/agent-a", "/repo/tmp/other/"],
        keeping: ["/repo/.git/worktrees/"]
    )

    private func event(_ path: String, _ flags: FileEvent.Flags = .modified) -> FileEvent {
        FileEvent(path: path, flags: flags)
    }

    @Test("Events inside agents' copies are ignored, the copy folder itself too; others count")
    func ignoresCopies() {
        #expect(!filter.isRelevant("/repo/.claude/worktrees/agent-a/src/main.swift"))
        #expect(!filter.isRelevant("/repo/.claude/worktrees/agent-a"))
        #expect(!filter.isRelevant("/repo/tmp/other/file"))
        #expect(!filter.isRelevant("/repo/tmp/other"))
        #expect(!filter.isRelevant("/repo/tmp/other/"))
        #expect(filter.isRelevant("/repo/tmp/otherwise/file"))
        #expect(filter.isRelevant("/repo/.claude/worktrees/agent-ab/file"))
        #expect(filter.isRelevant("/repo/src/main.swift"))
    }

    @Test("Git's records of worktrees always count")
    func keepsWorktreeRecords() {
        #expect(filter.isRelevant("/repo/.git/worktrees/agent-a/HEAD"))
        let inside = WorktreeEventFilter(ignoring: ["/repo/"], keeping: ["/repo/.git/worktrees"])
        #expect(inside.isRelevant("/repo/.git/worktrees/x/locked"))
        #expect(!inside.isRelevant("/repo/src/a"))
    }

    @Test("A batch refreshes when one event counts or events were dropped")
    func batches() {
        let ignored = event("/repo/.claude/worktrees/agent-a/a")
        #expect(filter.refreshScope(for: [ignored, event("/repo/tmp/other/b")]) == nil)
        #expect(filter.refreshScope(for: [ignored, event("/repo/README.md")]) != nil)
        #expect(filter.refreshScope(for: [event("/repo/.claude/worktrees/agent-a/a", .mustRescan)]) != nil)
        #expect(filter.refreshScope(for: []) != nil)
    }
}

@Suite("Workspace environment")
@MainActor
struct WorkspaceEnvironmentTests {
    @Test("Panes in a workspace get its name and number; panes of the main checkout do not")
    func paneEnvironment() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await harness.open()
        let shell = project.tabState.addTab(in: project.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        #expect(shell?.command?.environment["DRAKKAR_WORKSPACE"] == "ws-3")
        #expect(shell?.command?.environment["DRAKKAR_WORKSPACE_INDEX"] == "3")

        let agent = project.tabState.addTab(
            in: project.workspaces[0].path,
            kind: .claude,
            start: .new()
        )
        let pane = agent.orderedPanes.first
        #expect(await eventually { pane?.command != nil })
        #expect(pane?.command?.environment["DRAKKAR_WORKSPACE"] == "ws-3")

        let main = project.tabState.newTab(.shell).orderedPanes.first
        #expect(main?.command?.environment["DRAKKAR_WORKSPACE"] == nil)
    }

    @Test("Panes in a workspace get its block of ports; panes of the main checkout do not")
    func portEnvironment() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await harness.open()
        #expect(await eventually { project.workspaces.first?.record.ports != nil })
        let shell = project.tabState.addTab(in: project.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        #expect(shell?.command?.environment["PORT"] == "41010")
        #expect(shell?.command?.environment["DRAKKAR_PORT_BASE"] == "41010")
        #expect(shell?.command?.environment["DRAKKAR_PORT_COUNT"] == "10")

        let main = project.tabState.newTab(.shell).orderedPanes.first
        #expect(main?.command?.environment["PORT"] == nil)
        #expect(main?.command?.environment["DRAKKAR_PORT_BASE"] == nil)
    }

    @Test("A workspace made before ports is given a block once, on refresh; the main checkout never")
    func lazyPorts() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1", "ws-2"]))
        let project = await harness.open()
        #expect(await eventually { project.workspaces.allSatisfy { $0.record.ports != nil } })
        #expect(project.workspaces.map(\.record.ports?.base) == [41010, 41020])
        #expect(project.main.record.ports == nil)
        let asked = harness.worktrees.portRuns.withLock { $0 }
        #expect(asked == [project.workspaces.map(\.path)])

        await project.refreshGit()
        #expect(harness.worktrees.portRuns.withLock { $0.count } == 1)
        #expect(project.workspaces.map(\.record.ports?.base) == [41010, 41020])
    }
}

@Suite("Ask claude to set up")
@MainActor
struct SetupAssistantStateTests {
    @Test("A new claude tab opens in the main checkout, named workspace setup, with the prompt as its start")
    func opensTab() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await harness.open()
        let pane = project.tabState.startSetupAssistant(prompt: "Set up please")
        let tab = project.tab(of: pane)
        #expect(tab?.customTitle == "workspace setup")
        #expect(tab?.workspacePath == project.main.path)
        #expect(pane.kind == .claude)
        #expect(project.activeTab === tab)
        #expect(await eventually { pane.command?.command?.hasSuffix(" -- 'Set up please'") == true })
    }
}

@Suite("Workspace names")
@MainActor
struct WorkspaceNameTests {
    private func model(_ folder: String, branch: String?, kind: WorktreeKind) -> WorkspaceModel {
        WorkspaceModel(
            path: URL(filePath: "/r/\(folder)/", directoryHint: .isDirectory),
            isMain: false,
            branch: branch,
            folderName: folder,
            kind: kind
        )
    }

    @Test("A workspace goes by its branch without the type, by its folder without a type, by Rename first")
    func names() {
        #expect(model("ws-4", branch: "feature/login-redirect", kind: .workspace).name == "login-redirect")
        #expect(model("ws-4", branch: "ws-4", kind: .workspace).name == "ws-4")
        #expect(model("ws-2", branch: "worktree-ws-2", kind: .inRepositoryWorkspace).name == "ws-2")
        #expect(model("ws-3", branch: nil, kind: .workspace).name == "ws-3")
        let renamed = model("ws-4", branch: "fix/a", kind: .workspace)
        renamed.rename("Auth")
        #expect(renamed.name == "Auth")
    }
}
