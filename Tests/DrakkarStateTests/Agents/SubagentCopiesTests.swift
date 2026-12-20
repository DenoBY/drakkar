import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Subagents' copies made by the real `worktree-create` script in a repository on disk, followed
/// through the hook events Claude Code sends (claude 2.1.301) and removed once they hold nothing.
@Suite("Subagent copies", .serialized, .hangGuard)
@MainActor
struct SubagentCopiesTests {
    static let session = "3a651bcb-7015-4a40-884c-756d61ef59d2"

    struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let tab: TabModel
        /// The main checkout's agent, which reports as a `claude` typed in its shell.
        let agent: String
        let scripts: WorktreeHooks.Paths
    }

    /// A repository on disk with the app open on it, a shell tab in its main checkout, and its session started.
    ///
    /// - Parameters:
    ///   - runner: The runner of the app's services; the fixture's own by default.
    ///   - hostWatchesFolders: Whether this Mac's host tells the app of the copies git lists; a test of a copy no
    ///     refresh has listed goes without, or the host's watch lists it, the sooner the slower the run.
    /// - Returns: The fixture.
    /// - Throws: When the repository or the tab cannot be made.
    func fixture(runner: (any ProcessRunner)? = nil, hostWatchesFolders: Bool = true) async throws -> Fixture {
        let disk = try await DiskWorkspaces(serviceRunner: runner, hostWatchesFolders: hostWatchesFolders)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let tab = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        let scripts = try WorktreeHooks.write(
            in: disk.base.appending(path: "support", directoryHint: .isDirectory)
        )
        let fixture = Fixture(disk: disk, project: project, tab: tab, agent: pane.agentID, scripts: scripts)
        // The session starts: the pane now runs it.
        send(fixture, .sessionStart)
        return fixture
    }

    func send(
        _ fixture: Fixture,
        _ name: ClaudeHookEvent.Name,
        session: String = session,
        subagent: String? = nil,
        tool: String? = nil,
        worktreePath: String? = nil,
        status: String? = nil,
        cwd: String? = nil,
        source: String? = nil,
        reason: String? = nil,
        background: Set<String>? = nil,
        tasks: [String: BackgroundTaskKind]? = nil
    ) {
        fixture.disk.app.handle(
            ClaudeHookEvent(
                name: name,
                sessionID: session,
                agentID: fixture.agent,
                subagentID: subagent,
                cwd: cwd.map { URL(filePath: $0, directoryHint: .isDirectory) },
                toolName: tool,
                source: source,
                reason: reason,
                toolWorktreePath: worktreePath.map { URL(filePath: $0, directoryHint: .isDirectory) },
                toolAgentID: tool == nil ? nil : subagent,
                toolStatus: status,
                backgroundAgents: background,
                backgroundTasks: tasks
            )
        )
    }

    /// Runs the hook as Claude Code does for the agent of `tab` in `folder` (the main checkout's by
    /// default) and returns the copy's path; `environment` in place of the tab's own.
    func makeCopy(
        _ fixture: Fixture,
        name: String,
        session: String = session,
        in folder: URL? = nil,
        tab: TabModel? = nil,
        environment: [String: String]? = nil
    ) async throws -> String {
        let environment = environment ?? fixture.project.worktrees.workspaceEnvironment(of: tab ?? fixture.tab)
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": session, "cwd": (folder ?? fixture.disk.repo()).path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": name,
        ])
        let result = try await fixture.disk.runner.run(
            ProcessRequest(
                executable: fixture.scripts.create.path(percentEncoded: false),
                environment: environment,
                input: input
            )
        )
        #expect(result.succeeded, "\(result.stderrText)")
        return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs the hook as ``makeCopy(_:name:session:in:tab:environment:)`` does, then gives the copy its own
    /// agent files with a snapshot, as an earlier Drakkar did.
    private func makeCopyAsBefore(
        _ fixture: Fixture,
        name: String,
        in folder: URL? = nil,
        environment: [String: String]? = nil
    ) async throws -> String {
        let path = try await makeCopy(fixture, name: name, in: folder, environment: environment)
        try await fixture.disk.copyAgentFilesAsBefore(
            into: URL(filePath: path, directoryHint: .isDirectory),
            from: folder ?? fixture.disk.repo()
        )
        return path
    }

    func copy(_ fixture: Fixture, at path: String) -> WorkspaceModel? {
        let key = PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory))
        return fixture.project.agentWorktrees.values.joined().first { PathKey.normalized($0.path) == key }
    }

    func branchExists(_ fixture: Fixture, _ branch: String) async throws -> Bool {
        try await fixture.disk.git("branch", "--list", branch, in: fixture.disk.repo()) != ""
    }

    /// Waits until the store has no pending checks, so "kept" is a result and not a race.
    func settled(_ fixture: Fixture) async -> Bool {
        await eventually {
            fixture.project.agentCopies.removalCheckTask == nil && fixture.project.watch.refreshTask == nil
        }
    }

    // MARK: - Tests

    @Test(
        "The pane's copy goes under the agents folder, shows under its workspace, and goes when its subagent stops clean"
    )
    func cleanCopyRemovedOnStop() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let folder = try #require(
            fixture.project.worktrees.workspaceEnvironment(of: fixture.tab)[WorkspaceEnvironment.agentWorktrees]
        )
        #expect(folder.hasSuffix("/agents/main"))
        #expect(folder.hasPrefix(WorkspaceEnvironment.path(of: fixture.disk.workspacesRoot)))

        send(fixture, .subagentStart, subagent: "a69a147c9ee25803e")
        let path = try await makeCopy(fixture, name: "agent-a69a147c9ee25803e")
        #expect(path == folder + "/agent-a69a147c9ee25803e")
        await project.refreshGit()
        let model = try #require(copy(fixture, at: path))
        #expect(model.parentPath == project.main.path)
        guard case .agent(let owner) = model.kind else {
            Issue.record("expected an agent's copy, got \(model.kind)")
            return
        }
        #expect(owner.agent == "claude")
        // Clean, but its subagent still works there.
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))

        send(fixture, .subagentStop, subagent: "a69a147c9ee25803e")
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await eventually { copy(fixture, at: path) == nil })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-a69a147c9ee25803e"))
    }

    @Test("A clean copy whose machine cannot be asked what runs in it stays, and goes once the machine answers")
    func uncheckedCopyStays() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a2")
        let path = try await makeCopy(fixture, name: "agent-a2")
        await fixture.project.refreshGit()
        fixture.disk.occupancy.unreached.withLock { $0 = true }
        send(fixture, .subagentStop, subagent: "a2")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        let model = try #require(copy(fixture, at: path))
        #expect(model.removalCheckedAt == nil)

        fixture.disk.occupancy.unreached.withLock { $0 = false }
        await fixture.project.refreshGit()
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
    }

    @Test("A copy found clean whose agent commits before the removal stays with its branch")
    func commitBeforeRemovalKeepsCopy() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a5")
        let path = try await makeCopy(fixture, name: "agent-a5")
        await fixture.project.refreshGit()
        fixture.disk.occupancy.unreached.withLock { $0 = true }
        send(fixture, .subagentStop, subagent: "a5")
        #expect(await settled(fixture))
        let model = try #require(copy(fixture, at: path))
        fixture.disk.occupancy.unreached.withLock { $0 = false }
        let clean = try #require(await fixture.project.agentCopies.cleanForRemoval(model))

        try fixture.disk.write("late.txt", "late\n", in: URL(filePath: path))
        try await fixture.disk.commitAll("late work", in: URL(filePath: path))
        #expect(await !fixture.project.agentCopies.remove(clean))
        #expect(fixture.disk.exists(URL(filePath: path)))
        #expect(try await branchExists(fixture, "drakkar/agent-a5"))
    }

    @Test("A copy with uncommitted changes stays after its subagent stops")
    func dirtyCopyStays() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a1")
        let path = try await makeCopy(fixture, name: "agent-a1")
        await fixture.project.refreshGit()
        try fixture.disk.write("notes.txt", "wip\n", in: URL(filePath: path))
        send(fixture, .subagentStop, subagent: "a1")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        #expect(copy(fixture, at: path) != nil)
    }

    @Test("A copy with commits its parent lacks stays, and goes once they are merged into the parent")
    func committedCopyStaysUntilMerged() async throws {
        let fixture = try await fixture()
        let repo = fixture.disk.repo()
        send(fixture, .subagentStart, subagent: "a2")
        let path = try await makeCopy(fixture, name: "agent-a2")
        try fixture.disk.write("feature.txt", "done\n", in: URL(filePath: path))
        try await fixture.disk.commitAll("subagent work", in: URL(filePath: path))
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a2")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))

        try await fixture.disk.git("merge", "--quiet", "--no-edit", "drakkar/agent-a2", in: repo)
        await fixture.project.refreshGit()
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-a2"))
    }

    @Test("A copy squashed into its parent goes with its branch, which `-d` would have kept")
    func squashedCopyGoesWithBranch() async throws {
        let fixture = try await fixture()
        let repo = fixture.disk.repo()
        send(fixture, .subagentStart, subagent: "a3")
        let path = try await makeCopy(fixture, name: "agent-a3")
        try fixture.disk.write("feature.txt", "done\n", in: URL(filePath: path))
        try await fixture.disk.commitAll("subagent work", in: URL(filePath: path))
        try await fixture.disk.git("merge", "--squash", "--quiet", "drakkar/agent-a3", in: repo)
        try await fixture.disk.commitAll("squash", in: repo)
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a3")
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-a3"))
    }

    @Test("A copy with a commit beyond what was squashed into its parent keeps its folder and branch")
    func copyWithNewCommitKeepsBranch() async throws {
        let fixture = try await fixture()
        let repo = fixture.disk.repo()
        send(fixture, .subagentStart, subagent: "a4")
        let path = try await makeCopy(fixture, name: "agent-a4")
        try fixture.disk.write("feature.txt", "done\n", in: URL(filePath: path))
        try await fixture.disk.commitAll("subagent work", in: URL(filePath: path))
        try await fixture.disk.git("merge", "--squash", "--quiet", "drakkar/agent-a4", in: repo)
        try await fixture.disk.commitAll("squash", in: repo)
        try fixture.disk.write("more.txt", "new\n", in: URL(filePath: path))
        try await fixture.disk.commitAll("more work", in: URL(filePath: path))
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a4")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        #expect(try await branchExists(fixture, "drakkar/agent-a4"))
    }

    @Test("A workspace's copies with commits stay until the workspace merges them, then go with their branches")
    func workspaceCopiesGoAfterMerge() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "login-redirect")
        let tab = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        var paths: [String] = []
        for (id, file) in [("b1", "alpha.txt"), ("b2", "beta.txt")] {
            send(fixture, .subagentStart, subagent: id)
            let path = try await makeCopy(fixture, name: "agent-\(id)", in: workspace.path, tab: tab)
            try disk.write(file, "\(file)\n", in: URL(filePath: path))
            try await disk.commitAll("Add \(file)", in: URL(filePath: path))
            paths.append(path)
        }
        await project.refreshGit()
        for id in ["b1", "b2"] { send(fixture, .subagentStop, subagent: id) }
        #expect(await settled(fixture))
        for path in paths {
            let model = try #require(copy(fixture, at: path))
            #expect(model.parentPath.map(PathKey.normalized) == PathKey.normalized(workspace.path))
            guard case .unmerged = model.copyState else {
                Issue.record("expected unmerged, got \(String(describing: model.copyState))")
                continue
            }
        }

        for id in ["b1", "b2"] {
            try await disk.git("merge", "--quiet", "--no-edit", "drakkar/agent-\(id)", in: workspace.path)
        }
        await project.refreshGit()
        for path in paths {
            #expect(await eventually { !disk.exists(URL(filePath: path)) })
        }
        #expect(await settled(fixture))
        #expect(try await disk.git("branch", "--list", "drakkar/agent-*", in: disk.repo()).isEmpty)
    }

    @Test("A workflow agent's copy is its agent's by SubagentStart's cwd: clean it goes on stop, committed after merge")
    func workflowCopiesFollowTheirAgents() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        // As claude 2.1.301 runs a workflow: WorktreeCreate names the copy after the run, then the agent
        // starts there with an id the name does not hold.
        let clean = try await makeCopy(fixture, name: "wf_27dbab16-c23-1")
        let committed = try await makeCopy(fixture, name: "wf_27dbab16-c23-2")
        send(fixture, .subagentStart, subagent: "a8d67197de145e85b", cwd: clean)
        send(fixture, .subagentStart, subagent: "a00a5fa5f1cbd3492", cwd: committed)
        // The workflow agent's own subagent works in the same folder; it does not own the copy.
        send(fixture, .subagentStart, subagent: "a1e0c0ffee0000000", cwd: clean)
        send(fixture, .subagentStop, subagent: "a1e0c0ffee0000000", cwd: clean)
        try disk.write("beta.txt", "beta\n", in: URL(filePath: committed))
        try await disk.commitAll("Add beta", in: URL(filePath: committed))
        await project.refreshGit()
        #expect(await settled(fixture))
        #expect(disk.exists(URL(filePath: clean)))

        send(fixture, .subagentStop, subagent: "a8d67197de145e85b", cwd: clean)
        send(fixture, .subagentStop, subagent: "a00a5fa5f1cbd3492", cwd: committed)
        // The session goes on: no SessionEnd removes them.
        #expect(await eventually { !disk.exists(URL(filePath: clean)) })
        #expect(await settled(fixture))
        #expect(disk.exists(URL(filePath: committed)))
        #expect(try await !branchExists(fixture, "drakkar/wf_27dbab16-c23-1"))

        try await disk.git("merge", "--quiet", "--no-edit", "drakkar/wf_27dbab16-c23-2", in: disk.repo())
        await project.refreshGit()
        #expect(await eventually { !disk.exists(URL(filePath: committed)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/wf_27dbab16-c23-2"))
    }

    @Test("A subagent started in a copy of another name does not own it: the copy waits for SessionEnd")
    func otherCopiesNotClaimed() async throws {
        let fixture = try await fixture()
        // `claude -w mywt`: a subagent of its session starts in the copy.
        let entered = try await makeCopy(fixture, name: "mywt")
        await fixture.project.refreshGit()
        send(fixture, .subagentStart, subagent: "a6", cwd: entered)
        send(fixture, .subagentStop, subagent: "a6", cwd: entered)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: entered)))
    }

    @Test("PostToolUse of a completed Agent call frees the copy it names when SubagentStop never came")
    func completedAgentCallFreesCopy() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a3")
        let path = try await makeCopy(fixture, name: "agent-a3")
        await fixture.project.refreshGit()
        // A background agent's call returns while it works: its copy stays.
        send(fixture, .postToolUse, subagent: "a3", tool: "Agent", worktreePath: path, status: "async_launched")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        send(fixture, .postToolUse, subagent: "a3", tool: "Agent", worktreePath: path, status: "completed")
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
    }

    @Test("A subagent's finish out of sight rings neither its copy nor the project")
    func finishedCopyRingsNothing() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let app = fixture.disk.app
        app.appWindows.keyWindowID = app.appWindows.window(of: project)?.id
        send(fixture, .subagentStart, subagent: "a5")
        let path = try await makeCopy(fixture, name: "agent-a5")
        try fixture.disk.write("notes.txt", "wip\n", in: URL(filePath: path))
        await project.refreshGit()
        _ = try #require(copy(fixture, at: path))
        send(fixture, .postToolUse, subagent: "a5", tool: "Agent", worktreePath: path, status: "async_launched")
        send(fixture, .subagentStop, subagent: "a5")
        // Uncommitted work keeps the copy.
        #expect(copy(fixture, at: path) != nil)
        #expect(project.unseenEvent == nil)
    }

    @Test("A background subagent's copy no refresh has listed goes on its SubagentStop, whose cwd is the copy")
    func unlistedCopyGoesOnStopInIt() async throws {
        let fixture = try await fixture(hostWatchesFolders: false)
        // As claude 2.1.302 runs a background Agent: its PostToolUse names no copy, no folder watcher refreshed.
        send(fixture, .postToolUse, subagent: "a10", tool: "Agent", status: "async_launched")
        let path = try await makeCopy(fixture, name: "agent-a10")
        send(fixture, .subagentStart, subagent: "a10", cwd: path)
        #expect(await settled(fixture))
        #expect(copy(fixture, at: path) == nil)

        send(fixture, .subagentStop, subagent: "a10", cwd: path)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-a10"))
    }

    @Test("A subagent's SubagentStop in a folder inside its unlisted copy still frees the copy")
    func unlistedCopyGoesOnStopInSubfolder() async throws {
        let fixture = try await fixture(hostWatchesFolders: false)
        let path = try await makeCopy(fixture, name: "agent-a11")
        send(fixture, .subagentStart, subagent: "a11", cwd: path)
        // The subagent ran `cd src`: an empty folder, which git does not see.
        let inside = URL(filePath: path).appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        #expect(await settled(fixture))

        send(fixture, .subagentStop, subagent: "a11", cwd: inside.path(percentEncoded: false))
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-a11"))
    }

    @Test("An unlisted copy that is dirty or holds commits its parent lacks stays with its branch after SubagentStop")
    func unlistedCopyWithWorkStays() async throws {
        let fixture = try await fixture(hostWatchesFolders: false)
        let dirty = try await makeCopy(fixture, name: "agent-a12")
        let committed = try await makeCopy(fixture, name: "agent-a13")
        send(fixture, .subagentStart, subagent: "a12", cwd: dirty)
        send(fixture, .subagentStart, subagent: "a13", cwd: committed)
        try fixture.disk.write("notes.txt", "wip\n", in: URL(filePath: dirty))
        try fixture.disk.write("feature.txt", "done\n", in: URL(filePath: committed))
        try await fixture.disk.commitAll("subagent work", in: URL(filePath: committed))
        #expect(await settled(fixture))

        send(fixture, .subagentStop, subagent: "a12", cwd: dirty)
        send(fixture, .subagentStop, subagent: "a13", cwd: committed)
        // The stop asks for the refresh that lists them; the counts check keeps them.
        #expect(await eventually { copy(fixture, at: dirty) != nil && copy(fixture, at: committed) != nil })
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: dirty)))
        #expect(fixture.disk.exists(URL(filePath: committed)))
        #expect(try await branchExists(fixture, "drakkar/agent-a12"))
        #expect(try await branchExists(fixture, "drakkar/agent-a13"))
    }

    @Test("A folder named like a subagent's copy but made without Drakkar's marker stays after SubagentStop in it")
    func unmarkedCopyStays() async throws {
        let fixture = try await fixture()
        let folder = try #require(
            fixture.project.worktrees.workspaceEnvironment(of: fixture.tab)[WorkspaceEnvironment.agentWorktrees]
        )
        let path = folder + "/agent-a14"
        let repo = fixture.disk.repo()
        try await fixture.disk.git("worktree", "add", "--quiet", "-b", "agent-a14", path, "HEAD", in: repo)
        send(fixture, .subagentStart, subagent: "a14", cwd: path)
        #expect(await settled(fixture))

        send(fixture, .subagentStop, subagent: "a14", cwd: path)
        // Its name asks for a refresh; without a marker the refresh leaves it alone.
        #expect(fixture.project.watch.refreshTask != nil)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        #expect(try await branchExists(fixture, "agent-a14"))
    }

    @Test("A SubagentStop in the main checkout asks for no refresh")
    func stopOutsideCopiesRefreshesNothing() async throws {
        let fixture = try await fixture(hostWatchesFolders: false)
        #expect(await settled(fixture))
        send(fixture, .subagentStart, subagent: "a15", cwd: fixture.disk.repo().path(percentEncoded: false))
        send(fixture, .subagentStop, subagent: "a15", cwd: fixture.disk.repo().path(percentEncoded: false))
        #expect(fixture.project.watch.refreshTask == nil)
    }

    @Test("A clean copy whose session no pane runs is swept; one of a live session waits for SessionEnd")
    func orphansSwept() async throws {
        let fixture = try await fixture()
        // Made before Drakkar heard of any subagent, by a session that no longer runs.
        let orphan = try await makeCopy(fixture, name: "agent-a4", session: "0b7a9f1e-dead-4bee-8000-000000000000")
        // `claude -w mywt` of the live session: no subagent id to follow.
        let entered = try await makeCopy(fixture, name: "mywt")
        await fixture.project.refreshGit()
        #expect(await eventually { !fixture.disk.exists(URL(filePath: orphan)) })
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: entered)))

        send(fixture, .sessionEnd)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: entered)) })
    }

    @Test("A background copy the agent forked keeps its subagent's copy while it runs, though the pane is not its")
    func forkedSessionKeepsItsCopy() async throws {
        let fixture = try await fixture()
        let fork = "6d1e2f3a-4b5c-4d6e-8f70-8192a3b4c5d6"
        send(fixture, .sessionStart, session: fork, source: "fork")
        // Made before its SubagentStart, as Claude Code does.
        let path = try await makeCopy(fixture, name: "agent-af0r4ed", session: fork)
        await fixture.project.refreshGit()
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))

        send(fixture, .subagentStart, session: fork, subagent: "af0r4ed")
        await fixture.project.refreshGit()
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        #expect(fixture.tab.orderedPanes.first?.sessionID == Self.session)

        send(fixture, .subagentStop, session: fork, subagent: "af0r4ed")
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
    }

    @Test("A copy on a branch its subagent checked out stays when it stops, and that branch is never deleted")
    func otherBranchStays() async throws {
        let fixture = try await fixture()
        let disk = fixture.disk
        // An ancestor of main checked out nowhere else: `branch -d` from main would take it.
        try await disk.git("branch", "develop", in: disk.repo())
        send(fixture, .subagentStart, subagent: "a7")
        let path = try await makeCopy(fixture, name: "agent-a7")
        try await disk.git("checkout", "--quiet", "develop", in: URL(filePath: path))
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a7")
        #expect(await settled(fixture))
        #expect(disk.exists(URL(filePath: path)))
        #expect(try await branchExists(fixture, "develop"))
        #expect(try await branchExists(fixture, "drakkar/agent-a7"))
    }

    @Test("An EnterWorktree copy stays through /clear and goes when that claude really ends")
    func enteredCopySurvivesClear() async throws {
        let fixture = try await fixture()
        let entered = try await makeCopy(fixture, name: "mywt")
        await fixture.project.refreshGit()
        // `/clear`: the claude in the copy goes on in a new session no pane has reported yet.
        send(fixture, .sessionEnd, reason: "clear")
        let next = "5d1c0b6e-1f2a-4b3c-9d4e-000000000002"
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: entered)))
        send(fixture, .sessionStart, session: next, source: "clear")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: entered)))

        send(fixture, .sessionEnd, session: next, reason: "prompt_input_exit")
        #expect(await eventually { !fixture.disk.exists(URL(filePath: entered)) })
        // The branch goes after the folder, in the same check.
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/mywt"))
    }

    @Test("A claude -w copy whose session has not reached its pane yet stays")
    func unheardSessionKeepsCopy() async throws {
        let fixture = try await fixture()
        // `claude -w feat` typed in a shell: the hook ran, SessionStart is still on its way.
        let entered = try await makeCopy(fixture, name: "feat", session: "7e6f5a4b-0000-4c3d-8e9f-000000000003")
        await fixture.project.refreshGit()
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: entered)))
    }

    @Test("A declined Agent call's copy works until a Stop listing the session's background subagents, then goes")
    func declinedCallCopyGoes() async throws {
        let fixture = try await fixture()
        let path = try await makeCopy(fixture, name: "agent-a11")
        await fixture.project.refreshGit()
        let model = try #require(copy(fixture, at: path))
        // The hook ran; the subagent's start may still be on its way.
        #expect(fixture.project.agentCopies.copyState(of: model) == .working)
        // The user declined the call and writes the next prompt, which may come mid-turn; a Stop without
        // the list cannot tell a queued background subagent.
        send(fixture, .userPromptSubmit)
        send(fixture, .stop)
        #expect(fixture.project.agentCopies.copyState(of: model) == .working)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))

        send(fixture, .stop, background: [])
        #expect(fixture.project.agentCopies.copyState(of: model) != .working)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-a11"))
    }

    @Test("A subagent's copy keeps its branch's name while the subagent may work there, without a tab of its own")
    func copyBranchNotRenamedWhileWorking() async throws {
        let fixture = try await fixture()
        let path = try await makeCopy(fixture, name: "agent-a11")
        await fixture.project.refreshGit()
        let model = try #require(copy(fixture, at: path))
        let branch = try #require(model.branch)
        #expect(fixture.project.tabs(for: model).isEmpty)
        let refusal = fixture.project.renameRefusal(ofBranch: branch)
        #expect(refusal == .agent(workspace: model.name, needsYou: false))
        #expect(refusal?.note == "agent is working")

        send(fixture, .stop, background: [])
        #expect(fixture.project.renameRefusal(ofBranch: branch) == nil)
        #expect(await settled(fixture))
    }

    @Test("A copy with work whose subagent never started stops working at the turn's Stop and stays")
    func unstartedCopyWithWorkStays() async throws {
        let fixture = try await fixture()
        let path = try await makeCopy(fixture, name: "agent-a12")
        await fixture.project.refreshGit()
        try fixture.disk.write("notes.txt", "wip\n", in: URL(filePath: path))
        let model = try #require(copy(fixture, at: path))
        send(fixture, .stop, background: [])
        #expect(fixture.project.agentCopies.copyState(of: model) != .working)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
    }

    @Test("A queued background subagent's copy survives the Stop and the prompt: launched or listed, it may start")
    func backgroundCallCopiesStay() async throws {
        let fixture = try await fixture()
        let launched = try await makeCopy(fixture, name: "agent-a13")
        let listed = try await makeCopy(fixture, name: "agent-a14")
        await fixture.project.refreshGit()
        // The main agent's call returned at once; the subagent has not started yet.
        fixture.disk.app.handle(
            ClaudeHookEvent(
                name: .postToolUse,
                sessionID: Self.session,
                agentID: fixture.agent,
                toolName: "Agent",
                toolAgentID: "a13",
                toolStatus: "async_launched"
            )
        )
        send(fixture, .stop, background: ["a14"])
        send(fixture, .userPromptSubmit)
        send(fixture, .stop, subagent: "a15", background: [])
        for path in [launched, listed] {
            let model = try #require(copy(fixture, at: path))
            #expect(fixture.project.agentCopies.copyState(of: model) == .working)
        }
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: launched)))
        #expect(fixture.disk.exists(URL(filePath: listed)))
    }

    @Test("A SubagentStart after the Stop that marked the copy, before its check, keeps it until its own stop")
    func startBeforeCheckKeepsCopy() async throws {
        let fixture = try await fixture()
        let path = try await makeCopy(fixture, name: "agent-a16")
        await fixture.project.refreshGit()
        let model = try #require(copy(fixture, at: path))
        send(fixture, .stop, background: [])
        send(fixture, .subagentStart, subagent: "a16")
        #expect(fixture.project.agentCopies.copyState(of: model) == .working)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        send(fixture, .subagentStop, subagent: "a16")
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
    }

    @Test("Only the Stop of the session that asked for the copy marks it")
    func otherSessionDoesNotMark() {
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: "/tmp/shop",
            name: "agent-a17",
            branch: "drakkar/agent-a17",
            base: "abc",
            createdBy: .subagent,
            agentName: "agent-a17",
            sessionID: "other-session",
            paneID: "pane-1"
        )
        let activity = SubagentActivity(copyNames: AgentDefinitions.known.registry.subagentCopyNames)
        let stop = { (session: String) in
            ClaudeHookEvent(name: .stop, sessionID: session, agentID: "pane-1", backgroundAgents: [])
        }
        #expect(activity.unstartedAgent(of: marker, endingTurn: stop(Self.session)) == nil)
        #expect(activity.unstartedAgent(of: marker, endingTurn: stop("other-session")) == "a17")
    }

    @Test("Closing the project cancels its pending copy checks: nothing is removed after")
    func closeCancelsChecks() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a9")
        let path = try await makeCopy(fixture, name: "agent-a9")
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a9")
        #expect(fixture.project.agentCopies.removalCheckTask != nil)
        fixture.project.close()
        #expect(fixture.project.agentCopies.removalCheckTask == nil)
        try await Task.sleep(for: .milliseconds(500))
        #expect(fixture.disk.exists(URL(filePath: path)))
    }

    @Test("Closing the last tab of a copy a Delete is removing leaves the copy to that Delete")
    func copyBeingDeletedIsNotCleaned() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let path = try await makeCopy(fixture, name: "deleting")
        await project.refreshGit()
        let model = try #require(copy(fixture, at: path))
        let copyTab = project.tabState.addTab(in: model.path, kind: .shell, start: nil)
        // Its claude ends: only the copy's tab keeps it.
        project.tabState.removeTab(fixture.tab)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))

        project.removals.removingWorktrees.insert(PathKey.normalized(model.path))
        project.tabState.removeTab(copyTab)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        #expect(copy(fixture, at: path) != nil)
    }

    // MARK: - Agent files

    private static let skill = ".claude/skills/build/SKILL.md"
    private static let newSkill = ".claude/skills/test/SKILL.md"

    /// Keeps `.claude` out of git with a skill on disk, as Drakkar does: without the folder-only slash, so
    /// the pattern hides an agent copy's link too.
    private func ignoreAgentFiles(_ fixture: Fixture) async throws {
        let repo = fixture.disk.repo()
        try fixture.disk.write(".gitignore", ".claude\n", in: repo)
        try await fixture.disk.commitAll("ignore", in: repo)
        try fixture.disk.write(Self.skill, "one\n", in: repo)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    @Test("A linked copy's agent-file edit is the main checkout's at once, and the copy goes when its subagent stops")
    func linkedEditGoesToMain() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        try await ignoreAgentFiles(fixture)
        send(fixture, .subagentStart, subagent: "a15")
        let path = try await makeCopy(fixture, name: "agent-a15")
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        try fixture.disk.write(Self.skill, "one\ntwo\n", in: folder)
        try fixture.disk.write(Self.newSkill, "new\n", in: folder)
        #expect(read(Self.skill, in: fixture.disk.repo()) == "one\ntwo\n")
        #expect(try await fixture.disk.git("status", "--porcelain", in: folder) == "")
        await project.refreshGit()
        let model = try #require(copy(fixture, at: path))
        #expect(!model.syncsAgentFiles)
        send(fixture, .subagentStop, subagent: "a15")
        #expect(await eventually { !fixture.disk.exists(folder) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-a15"))
        #expect(read(Self.skill, in: fixture.disk.repo()) == "one\ntwo\n")
        #expect(read(Self.newSkill, in: fixture.disk.repo()) == "new\n")
    }

    @Test("A copy with its own agent files whose only change is an edit stays unmerged at its stop, goes once carried")
    func agentFileEditKeepsCopyUntilCarried() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        try await ignoreAgentFiles(fixture)
        send(fixture, .subagentStart, subagent: "a16")
        let path = try await makeCopyAsBefore(fixture, name: "agent-a16")
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        try fixture.disk.write(Self.skill, "one\ntwo\n", in: folder)
        await project.refreshGit()
        send(fixture, .subagentStop, subagent: "a16")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(folder))
        let model = try #require(copy(fixture, at: path))
        #expect(project.agentCopies.copyState(of: model) == .unmerged(additions: 0, deletions: 0))
        #expect(read(Self.skill, in: fixture.disk.repo()) == "one\n")

        await project.agentCopies.carryAgentFiles(of: model, .toBase)
        #expect(read(Self.skill, in: fixture.disk.repo()) == "one\ntwo\n")
        #expect(await eventually { !fixture.disk.exists(folder) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-a16"))
    }

    @Test("A copy with own agent files it did not edit goes at its subagent's stop, Claude Code's runtime state too")
    func uneditedAgentFilesGo() async throws {
        let fixture = try await fixture()
        try await ignoreAgentFiles(fixture)
        send(fixture, .subagentStart, subagent: "a17")
        let path = try await makeCopyAsBefore(fixture, name: "agent-a17")
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        #expect(read(Self.skill, in: folder) == "one\n")
        // As `/loop` leaves them: the copy's own, never an edit.
        try fixture.disk.write(".claude/scheduled_tasks.json", "[]\n", in: folder)
        try fixture.disk.write(".claude/routines/.state/run.json", "{}\n", in: folder)
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a17")
        #expect(await eventually { !fixture.disk.exists(folder) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-a17"))
    }

    @Test("A copy with commits and an agent-file edit goes once merged, its edit carried first, as before")
    func mergedCopyCarriesAndGoes() async throws {
        let fixture = try await fixture()
        let repo = fixture.disk.repo()
        try await ignoreAgentFiles(fixture)
        send(fixture, .subagentStart, subagent: "a18")
        let path = try await makeCopyAsBefore(fixture, name: "agent-a18")
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        try fixture.disk.write(Self.skill, "one\ntwo\n", in: folder)
        try fixture.disk.write("feature.txt", "done\n", in: folder)
        try await fixture.disk.commitAll("subagent work", in: folder)
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a18")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(folder))

        try await fixture.disk.git("merge", "--quiet", "--no-edit", "drakkar/agent-a18", in: repo)
        await fixture.project.refreshGit()
        #expect(await eventually { !fixture.disk.exists(folder) })
        #expect(await settled(fixture))
        #expect(read(Self.skill, in: repo) == "one\ntwo\n")
        #expect(try await !branchExists(fixture, "drakkar/agent-a18"))
    }

    @Test("Clean up leaves a copy whose only change is an agent-file edit, and takes it once the edit is carried")
    func cleanUpKeepsAgentFileEdits() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        try await ignoreAgentFiles(fixture)
        send(fixture, .subagentStart, subagent: "a19")
        let path = try await makeCopyAsBefore(fixture, name: "agent-a19")
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        // Off its own branch, the automatic removal leaves it to Clean up.
        try await fixture.disk.git("switch", "--quiet", "-c", "mine", in: folder)
        try fixture.disk.write(Self.skill, "one\ntwo\n", in: folder)
        await project.refreshGit()
        send(fixture, .subagentStop, subagent: "a19")
        #expect(await settled(fixture))
        let model = try #require(copy(fixture, at: path))

        let kept = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(kept.going.isEmpty)
        #expect(kept.staying.map(\.name) == ["agent-a19"])
        #expect(
            kept.staying.first?.reason
                == .work(additions: 0, deletions: 0, uncommitted: 0, commits: 0, agentFiles: .files([Self.skill]))
        )
        guard case .done("No clean agent worktrees", let detail) = project.notice else {
            Issue.record("expected the notice, got \(String(describing: project.notice))")
            return
        }
        #expect(detail == "agent-a19: 1 synced file not carried to main.")
        #expect(project.agentCopies.cleanCopyCount(under: project.main.path) == 0)

        await project.agentCopies.carryAgentFiles(of: model, .toBase)
        #expect(project.agentCopies.copyState(of: model) == .clean)
        let plan = try #require(await project.agentCopies.planCleanup(under: project.main.path))
        #expect(plan.going.map(\.copy.folderName) == ["agent-a19"])
        await project.agentCopies.runCleanup(plan)
        #expect(!fixture.disk.exists(folder))
        #expect(read(Self.skill, in: fixture.disk.repo()) == "one\ntwo\n")
    }

    /// A copy off its own branch, so the automatic removal leaves it to the user, with `edits` written; with
    /// its own agent files as an earlier Drakkar made them unless `linked`.
    private func keptCopy(_ fixture: Fixture, name: String, writing edits: [String: String], linked: Bool = false)
        async throws -> WorkspaceModel
    {
        try await ignoreAgentFiles(fixture)
        let path = try await linked ? makeCopy(fixture, name: name) : makeCopyAsBefore(fixture, name: name)
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        try await fixture.disk.git("switch", "--quiet", "-c", "mine-\(name)", in: folder)
        for (file, text) in edits { try fixture.disk.write(file, text, in: folder) }
        await fixture.project.refreshGit()
        return try #require(copy(fixture, at: path))
    }

    @Test("Delete of a copy kept by an agent-file edit lists it under LOST WITH IT and goes only with the tick")
    func deleteAsksForAgentFileEdits() async throws {
        let fixture = try await fixture()
        let model = try await keptCopy(fixture, name: "agent-a20", writing: [:])
        let review = fixture.disk.center.store(for: fixture.project)

        await review.finish.beginDelete(model)
        let unedited = try review.deleteDialog()
        #expect(unedited.lostAgentFiles.isEmpty)
        // The agent edits a skill after the dialog opened: what it showed is not what goes.
        try fixture.disk.write(Self.skill, "one\ntwo\n", in: model.path)
        await review.finish.runDelete(choice: unedited.defaultChoice)
        #expect(fixture.disk.exists(model.path))
        guard case .failure(let title, let detail) = review.notice else {
            Issue.record("expected a refusal, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "agent-a20 not deleted: it changed")
        #expect(detail == "New synced-file edits in agent-a20: \(Self.skill)")

        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.map(\.summary) == ["1 synced file not carried to main"])
        #expect(facts.lostAgentFiles.map(\.paths) == [[Self.skill]])
        #expect(facts.outcome == .ready)
        #expect(!facts.defaultChoice.confirmedLosingWork)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(fixture.disk.exists(model.path))
        #expect(
            review.notice
                == .failure(
                    title: "agent-a20 not deleted",
                    detail: "Confirm the work that would be lost and the worktrees in use first."
                )
        )

        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        await review.finish.runDelete(choice: choice)
        #expect(!fixture.disk.exists(model.path))
        #expect(read(Self.skill, in: fixture.disk.repo()) == "one\n")
    }

    @Test("Delete of a copy with uncommitted code and agent-file edits lists both under one tick")
    func deleteListsCodeAndAgentFiles() async throws {
        let fixture = try await fixture()
        let model = try await keptCopy(
            fixture,
            name: "agent-a21",
            writing: [Self.skill: "one\ntwo\n", Self.newSkill: "new\n", "notes.txt": "draft\n"]
        )
        let review = fixture.disk.center.store(for: fixture.project)

        await review.finish.beginDelete(model)
        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.map(\.summary) == ["2 synced files not carried to main"])
        #expect(facts.lostAgentFiles.map(\.paths) == [[Self.skill, Self.newSkill]])
        guard case .needsConfirmation(let summary) = facts.outcome else {
            Issue.record("expected the uncommitted file to need a confirmation")
            return
        }
        #expect(summary.losesWork)
        var choice = facts.defaultChoice
        choice.confirmedLosingWork = true
        await review.finish.runDelete(choice: choice)
        #expect(!fixture.disk.exists(model.path))
    }

    @Test("Delete of a linked copy asks nothing about the agent files it edited and leaves the main checkout's")
    func deleteOfLinkedCopy() async throws {
        let fixture = try await fixture()
        let model = try await keptCopy(fixture, name: "agent-a27", writing: [Self.skill: "one\ntwo\n"], linked: true)
        let review = fixture.disk.center.store(for: fixture.project)

        await review.finish.beginDelete(model)
        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.isEmpty)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!fixture.disk.exists(model.path))
        #expect(read(Self.skill, in: fixture.disk.repo()) == "one\ntwo\n")
    }

    @Test("Delete of a copy without agent-file edits asks nothing about them")
    func deleteWithoutAgentFileEdits() async throws {
        let fixture = try await fixture()
        let model = try await keptCopy(fixture, name: "agent-a22", writing: [:])
        let review = fixture.disk.center.store(for: fixture.project)

        await review.finish.beginDelete(model)
        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.isEmpty)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!fixture.disk.exists(model.path))
    }

    @Test("Delete of a workspace lists the agent-file edits of an agent's copy inside it under the same tick")
    func deleteOfWorkspaceListsNestedCopyAgentFiles() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let repo = disk.repo()
        try disk.write(".gitignore", "CLAUDE.md\n.claude/\n", in: repo)
        try await disk.commitAll("ignore", in: repo)
        try disk.write("CLAUDE.md", "# Rules\n", in: repo)
        let workspace = try await disk.newWorkspace(in: project)
        send(fixture, .subagentStart, subagent: "a26")
        // In the workspace's own `.claude/worktrees`, as Claude Code puts a copy: it goes with the workspace.
        let inside = workspace.path.appending(path: ".claude/worktrees", directoryHint: .isDirectory)
        let path = try await makeCopyAsBefore(
            fixture,
            name: "agent-a26",
            in: workspace.path,
            environment: [WorkspaceEnvironment.agentWorktrees: WorkspaceEnvironment.path(of: inside)]
        )
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        #expect(folder.path(percentEncoded: false).hasPrefix(workspace.path.path(percentEncoded: false)))
        try disk.write("CLAUDE.md", "# Rules\n\nRun the tests.\n", in: folder)
        await project.refreshGit()
        let review = disk.center.store(for: project)

        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.map(\.summary) == ["1 synced file in agent-a26 not carried to \(workspace.name)"])
        #expect(facts.lostAgentFiles.map(\.paths) == [["CLAUDE.md"]])
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(disk.exists(workspace.path))
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        choice.confirmedBusy = true
        await review.finish.runDelete(choice: choice)
        #expect(!disk.exists(workspace.path))
    }

    /// Commits a file in `model` and merges its branch into the main checkout, as a terminal would.
    private func mergeIntoMain(_ fixture: Fixture, _ model: WorkspaceModel) async throws {
        try fixture.disk.write("feature-\(model.folderName).txt", "done\n", in: model.path)
        try await fixture.disk.commitAll("copy work", in: model.path)
        let branch = try #require(model.branch)
        try await fixture.disk.git("merge", "--quiet", "--no-edit", branch, in: fixture.disk.repo())
        await fixture.project.refreshGit()
    }

    @Test("Delete of a merged copy carries its agent-file edits first and asks nothing about them")
    func deleteOfMergedCopyCarriesFirst() async throws {
        let fixture = try await fixture()
        let model = try await keptCopy(fixture, name: "agent-a23", writing: [Self.skill: "one\ntwo\n"])
        try await mergeIntoMain(fixture, model)
        let review = fixture.disk.center.store(for: fixture.project)

        await review.finish.beginDelete(model)
        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.isEmpty)
        #expect(read(Self.skill, in: fixture.disk.repo()) == "one\ntwo\n")
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!fixture.disk.exists(model.path))
    }

    @Test("Delete of a merged copy whose carry left a conflict lists the file and needs the tick")
    func deleteOfMergedCopyWithConflict() async throws {
        let fixture = try await fixture()
        let model = try await keptCopy(fixture, name: "agent-a24", writing: [Self.skill: "one\ntwo\n"])
        // Both sides changed the same line: the carry cannot write it.
        try fixture.disk.write(Self.skill, "one\nmain\n", in: fixture.disk.repo())
        try await mergeIntoMain(fixture, model)
        let review = fixture.disk.center.store(for: fixture.project)

        await review.finish.beginDelete(model)
        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.map(\.paths) == [[Self.skill]])
        #expect(!facts.defaultChoice.confirmedLosingWork)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(fixture.disk.exists(model.path))
        #expect(read(Self.skill, in: fixture.disk.repo()) == "one\nmain\n")
    }

    @Test("Delete of a copy whose agent files cannot be read says so, needs the tick and still goes with it")
    func deleteOfUnreadableAgentFiles() async throws {
        let fixture = try await fixture()
        let model = try await keptCopy(fixture, name: "agent-a25", writing: [:])
        let skills = model.path.appending(path: ".claude/skills/build", directoryHint: .isDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: skills.path(percentEncoded: false))
        await fixture.project.worktrees.refreshBusy()
        #expect(model.agentFileEdits == .unreadable)
        // Kept, but its row names no count: `unmerged`.
        #expect(model.copyWork.exists && !model.copyWork.holdsOnlyAgentFiles)
        let review = fixture.disk.center.store(for: fixture.project)

        await review.finish.beginDelete(model)
        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.map(\.summary) == ["Synced files could not be read"])
        #expect(facts.lostAgentFiles.map(\.paths) == [[]])
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(fixture.disk.exists(model.path))
        // Still unreadable when read again: the tick it showed is the tick that counts.
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        await review.finish.runDelete(choice: choice)
        #expect(!fixture.disk.exists(model.path))
        // The folder went to the trash locked: the fixture's cleanup needs its permissions back.
        _ = try await fixture.disk.runner.run(
            ProcessRequest(
                executable: "/bin/chmod",
                arguments: ["-R", "u+rwx", fixture.disk.base.path(percentEncoded: false)]
            )
        )
    }

    // MARK: - Lifecycle

    @Test("A background subagent's SubagentStop that still lists it is a pause: its copy stays until it really stops")
    func pausedSubagentKeepsCopy() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a20")
        let path = try await makeCopy(fixture, name: "agent-a20")
        await fixture.project.refreshGit()
        let model = try #require(copy(fixture, at: path))
        // It waits for its own background subagent a21: Claude Code stops it and starts it again later.
        send(fixture, .subagentStop, subagent: "a20", background: ["a20", "a21"])
        #expect(fixture.project.agentCopies.copyState(of: model) == .working)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))

        send(fixture, .subagentStart, subagent: "a20")
        send(fixture, .subagentStop, subagent: "a20", background: [])
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
    }

    @Test("A copy stays while a copy made inside it lives, and goes once that one is gone")
    func nestedCopyKeepsOuter() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a22")
        let outer = try await makeCopy(fixture, name: "agent-a22")
        send(fixture, .subagentStart, subagent: "a23")
        let outerFolder = URL(filePath: outer, directoryHint: .isDirectory)
        let inner = try await makeCopy(fixture, name: "agent-a23", in: outerFolder)
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a22")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: outer)))

        send(fixture, .subagentStop, subagent: "a23")
        #expect(await eventually { !fixture.disk.exists(URL(filePath: inner)) })
        #expect(await eventually { !fixture.disk.exists(URL(filePath: outer)) })
    }

    @Test("A clean copy a process left by its stopped subagent keeps goes once that process exits")
    func strayProcessKeepsCopyUntilItExits() async throws {
        let fixture = try await fixture()
        fixture.disk.app.agentRuns.busyProcessCheckInterval = .milliseconds(50)
        send(fixture, .subagentStart, subagent: "a67")
        let path = try await makeCopy(fixture, name: "agent-a67")
        let stray = try await startStray(in: path)
        defer { kill(stray, SIGKILL) }
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a67")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        let model = try #require(copy(fixture, at: path))
        #expect(fixture.project.agentCopies.copyState(of: model) == .working)

        kill(stray, SIGKILL)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
    }

    /// Starts `sleep` in `folder` as a process left behind: launchd's child, not the test's.
    func startStray(in folder: String) async throws -> pid_t {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", #"cd "$1" && (/bin/sleep 600 </dev/null >/dev/null 2>&1 & echo $!)"#, "sh", folder]
        shell.standardOutput = Pipe()
        let text = String(bytes: try await runToEnd(shell), encoding: .utf8) ?? ""
        return try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @Test("The main agent's Stop that no longer lists a running subagent ends it, and frees its copy")
    func stopListEndsSubagent() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a24")
        let path = try await makeCopy(fixture, name: "agent-a24")
        await fixture.project.refreshGit()
        // Its SubagentStop got lost, or it was stopped from /tasks.
        send(fixture, .stop, background: ["a24"])
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        send(fixture, .stop, background: [])
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
    }

    @Test("A Stop of another session, or one while a workflow runs, ends no subagent it never listed")
    func stopListSparesOthers() {
        let other = "0b7a9f1e-0000-4bee-8000-000000000001"
        let start = { (id: String, session: String) in
            ClaudeHookEvent(name: .subagentStart, sessionID: session, agentID: "pane-1", subagentID: id)
        }
        var activity = SubagentActivity(copyNames: AgentDefinitions.known.registry.subagentCopyNames)
        activity.record(start("a25", Self.session))
        activity.record(start("a26", other))
        activity.record(
            ClaudeHookEvent(
                name: .stop,
                sessionID: other,
                agentID: "pane-1",
                backgroundAgents: [],
                backgroundTasks: [:]
            )
        )
        #expect(activity.running == ["a25"])

        // A workflow's agents may be missing from the list while they run.
        activity.record(start("a27", Self.session))
        activity.record(
            ClaudeHookEvent(
                name: .stop,
                sessionID: Self.session,
                agentID: "pane-1",
                backgroundAgents: ["a25"],
                backgroundTasks: [:]
            )
        )
        #expect(activity.running == ["a25"])
        activity.record(start("a28", Self.session))
        activity.record(
            ClaudeHookEvent(
                name: .stop,
                sessionID: Self.session,
                agentID: "pane-1",
                backgroundAgents: [],
                backgroundTasks: ["w1": .workflow]
            )
        )
        #expect(activity.running == ["a28"])
    }

    @Test(
        "A background subagent that reports while still listed is over at the next Stop; one awaiting its shell is not"
    )
    func reportedWhileListedEndsAtNextStop() {
        func event(
            _ name: ClaudeHookEvent.Name,
            _ subagent: String?,
            _ agents: Set<String>?,
            _ tasks: [String: BackgroundTaskKind]?
        ) -> ClaudeHookEvent {
            ClaudeHookEvent(
                name: name,
                sessionID: Self.session,
                agentID: "pane-1",
                subagentID: subagent,
                backgroundAgents: agents,
                backgroundTasks: tasks
            )
        }
        let launch = { (id: String) in
            ClaudeHookEvent(
                name: .postToolUse,
                sessionID: Self.session,
                agentID: "pane-1",
                toolName: "Agent",
                toolAgentID: id,
                toolStatus: "async_launched"
            )
        }
        let marker = { (id: String) in
            DrakkarWorktreeMarker(
                id: UUID(),
                projectRoot: "/tmp/shop",
                name: "agent-\(id)",
                branch: "drakkar/agent-\(id)",
                base: "abc",
                createdBy: .subagent,
                agentName: "agent-\(id)",
                sessionID: Self.session,
                paneID: "pane-1"
            )
        }
        let mayWork = { (activity: SubagentActivity, id: String) in
            let path = URL(filePath: "/tmp/shop-agents/agent-\(id)", directoryHint: .isDirectory)
            return activity.mayWork(in: marker(id), at: path, liveSessions: [Self.session])
        }
        var activity = SubagentActivity(copyNames: AgentDefinitions.known.registry.subagentCopyNames)
        for id in ["a65", "a66"] {
            activity.record(event(.subagentStart, id, nil, nil))
            activity.record(launch(id))
        }
        // a66 ends its turn with its own build still running: it wakes once the build is done.
        activity.record(event(.subagentStop, "a66", ["a65", "a66"], ["b1": .shell]))
        activity.record(event(.stop, nil, ["a65", "a66"], ["b1": .shell]))
        #expect(mayWork(activity, "a66"))

        activity.record(event(.subagentStart, "a66", nil, nil))
        activity.record(event(.subagentStop, "a66", ["a65", "a66"], [:]))
        activity.record(event(.stop, nil, ["a65"], [:]))
        #expect(!mayWork(activity, "a66"))
        #expect(mayWork(activity, "a65"))

        // a65 reports with nothing of its own left running; its own SubagentStop still lists it.
        activity.record(event(.subagentStop, "a65", ["a65"], [:]))
        activity.record(event(.userPromptSubmit, nil, nil, nil))
        activity.record(event(.stop, nil, [], [:]))
        #expect(!mayWork(activity, "a65"))
        #expect(activity.running.isEmpty)
    }

    @Test("A subagent still running when its claude really ends frees its copy")
    func sessionEndEndsSubagent() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a29")
        let path = try await makeCopy(fixture, name: "agent-a29")
        await fixture.project.refreshGit()
        send(fixture, .sessionEnd, reason: "other")
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
    }

    @Test("A copy of an earlier run whose subagent this run never heard of does not work for its resumed session")
    func earlierCopyNotWorkingForResumedSession() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a30")
        let path = try await makeCopy(fixture, name: "agent-a30")
        try fixture.disk.write("notes.txt", "wip\n", in: URL(filePath: path))
        await fixture.disk.relaunch()
        let reopened = try #require(fixture.disk.app.appWindows.projects.first)
        #expect(
            await eventually { reopened.watch.refreshTask == nil && !reopened.agentCopies.subagentCopies().isEmpty }
        )
        // The restored tab resumes the session that asked for the copy.
        let pane = try #require(reopened.tabs.first?.orderedPanes.first)
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: Self.session, agentID: pane.agentID))
        #expect(fixture.disk.app.agentRuns.liveAgentSessions.contains(Self.session))
        let model = try #require(reopened.agentCopies.subagentCopies().first?.copy)
        #expect(reopened.agentCopies.copyState(of: model) != .working)
    }

    @Test("A claude -w copy goes when the pane of its claude closes or its claude dies, with no SessionEnd")
    func closedPaneEndsSession() async throws {
        let fixture = try await fixture()
        let closed = try await makeCopy(fixture, name: "closed")
        await fixture.project.refreshGit()
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: closed)))
        fixture.project.tabState.removeTab(fixture.tab)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: closed)) })

        let tab = fixture.project.tabState.addTab(in: fixture.project.main.path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        let session = "6c2b8e1d-0000-4a5b-9c8d-000000000004"
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        let died = try await makeCopy(fixture, name: "died", session: session, tab: tab)
        await fixture.project.refreshGit()
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: died)))
        // The claude typed in the shell was killed: the shell's command finished.
        fixture.project.panePrograms.commandFinished(in: pane)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: died)) })
    }

    @Test("The copies of a pane's session go once its end is noted, though the pane still shows the session")
    func endedPaneFreesCopiesWhileShown() async throws {
        let fixture = try await fixture()
        // Made for a subagent Drakkar has not heard of, and by `claude -w` of the session.
        let unheard = try await makeCopy(fixture, name: "agent-a40")
        let entered = try await makeCopy(fixture, name: "listed")
        await fixture.project.refreshGit()
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: unheard)))
        #expect(fixture.disk.exists(URL(filePath: entered)))
        // Its caller has not closed the pane or marked it exited yet, and does not here.
        let pane = try #require(fixture.tab.orderedPanes.first)
        fixture.disk.app.agentRuns.endSubagentSessions(of: [pane])
        #expect(pane.kind == .claude && pane.exit == nil && pane.sessionID == Self.session)
        #expect(!fixture.disk.app.agentRuns.liveAgentSessions.contains(Self.session))
        #expect(
            await eventually {
                !fixture.disk.exists(URL(filePath: unheard)) && !fixture.disk.exists(URL(filePath: entered))
            }
        )
    }

    @Test("A claude -w copy goes at the SessionEnd of Drakkar's own claude, before its pane reports the exit")
    func sessionEndOfOwnClaudeFreesCopy() async throws {
        let fixture = try await fixture()
        let tab = fixture.project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let session = try #require(pane.sessionID)
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        let entered = try await makeCopy(fixture, name: "own", session: session, tab: tab)
        await fixture.project.refreshGit()
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: entered)))
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .sessionEnd, sessionID: session, agentID: pane.agentID, reason: "prompt_input_exit")
        )
        #expect(pane.exit == nil)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: entered)) })
    }

    @Test("A claude -w copy that SessionEnd's check kept is checked again when its pane reports the exit")
    func exitChecksAgainAfterSessionEnd() async throws {
        let fixture = try await fixture()
        let tab = fixture.project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let session = try #require(pane.sessionID)
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        let entered = try await makeCopy(fixture, name: "exiting", session: session, tab: tab)
        await fixture.project.refreshGit()
        // What keeps it at SessionEnd, as the exiting claude still in it would.
        try fixture.disk.write("notes.txt", "wip\n", in: URL(filePath: entered))
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .sessionEnd, sessionID: session, agentID: pane.agentID, reason: "prompt_input_exit")
        )
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: entered)))
        try FileManager.default.removeItem(at: URL(filePath: entered).appending(path: "notes.txt"))
        fixture.project.panePrograms.paneExited(pane, code: 0)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: entered)) })
    }

    @Test("A claude -w copy kept at its claude's exit stays once Restart resumes its session, before SessionStart")
    func restartedSessionKeepsCopy() async throws {
        let fixture = try await fixture()
        let tab = fixture.project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let session = try #require(pane.sessionID)
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        fixture.disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: session, agentID: pane.agentID))
        let entered = try await makeCopy(fixture, name: "again", session: session, tab: tab)
        await fixture.project.refreshGit()
        // Uncommitted work keeps it when its claude dies.
        let notes = URL(filePath: entered).appending(path: "notes.txt")
        try fixture.disk.write("notes.txt", "wip\n", in: URL(filePath: entered))
        fixture.project.panePrograms.paneExited(pane, code: 1)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: entered)))

        fixture.project.panePrograms.restart(pane)
        #expect(pane.sessionID == session)
        try FileManager.default.removeItem(at: notes)
        fixture.project.agentCopies.scheduleSubagentCopyChecks(
            of: fixture.project.agentCopies.subagentCopies().map(\.copy)
        )
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: entered)))
    }

    @Test("Of two claudes in one session, the end of one stops only its own subagents, and the other keeps its copies")
    func sharedSessionOutlivesOneClaude() {
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: "/tmp/shop",
            name: "agent-a62",
            branch: "drakkar/agent-a62",
            base: "abc",
            createdBy: .subagent,
            agentName: "agent-a62",
            sessionID: Self.session,
            paneID: "pane-2"
        )
        let path = URL(filePath: "/tmp/shop-agents/agent-a62", directoryHint: .isDirectory)
        var activity = SubagentActivity(copyNames: AgentDefinitions.known.registry.subagentCopyNames)
        // `claude -r` of the session in a second pane, which does not fork it.
        for pane in ["pane-1", "pane-2"] {
            activity.record(ClaudeHookEvent(name: .sessionStart, sessionID: Self.session, agentID: pane))
        }
        activity.record(
            ClaudeHookEvent(name: .subagentStart, sessionID: Self.session, agentID: "pane-1", subagentID: "a60")
        )
        activity.record(
            ClaudeHookEvent(name: .subagentStart, sessionID: Self.session, agentID: "pane-2", subagentID: "a61")
        )
        activity.endPane("pane-1", session: Self.session)
        #expect(activity.running == ["a61"])
        #expect(activity.mayWork(in: marker, at: path, liveSessions: [Self.session]))

        activity.record(
            ClaudeHookEvent(name: .sessionEnd, sessionID: Self.session, agentID: "pane-2", reason: "prompt_input_exit")
        )
        #expect(activity.running.isEmpty)
        #expect(!activity.mayWork(in: marker, at: path, liveSessions: []))
    }

    @Test("A session two panes run keeps its copies when one exits and forks at its Restart; they go with the other")
    func sharedSessionCopiesGoWithLastPane() async throws {
        let fixture = try await fixture()
        let shell = try #require(fixture.tab.orderedPanes.first)
        let tab = fixture.project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        // `claude -r` of the shell's session in Drakkar's own pane.
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: Self.session, agentID: pane.agentID, source: "resume")
        )
        send(fixture, .subagentStart, subagent: "a63")
        let running = try await makeCopy(fixture, name: "agent-a63")
        let unheard = try await makeCopy(fixture, name: "agent-a64")
        let entered = try await makeCopy(fixture, name: "shared")
        let copies = [running, unheard, entered].map { URL(filePath: $0) }
        await fixture.project.refreshGit()

        fixture.project.panePrograms.paneExited(pane, code: 1)
        #expect(await settled(fixture))
        #expect(copies.allSatisfy(fixture.disk.exists))
        #expect(fixture.disk.app.agentRuns.subagentActivity.running.contains("a63"))
        // The shell's claude still runs the session: Restart forks it.
        fixture.project.panePrograms.restart(pane)
        #expect(await eventually { pane.sessionID != Self.session })
        fixture.project.agentCopies.scheduleSubagentCopyChecks(
            of: fixture.project.agentCopies.subagentCopies().map(\.copy)
        )
        #expect(await settled(fixture))
        #expect(copies.allSatisfy(fixture.disk.exists))

        fixture.project.panePrograms.commandFinished(in: shell)
        #expect(await eventually { !copies.contains(where: fixture.disk.exists) })
    }

    @Test(
        "A sub-subagent's copy stays its workspace's when the copy it was made in is gone, and goes once merged there"
    )
    func nestedCopyKeepsItsWorkspace() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "nested")
        let tab = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        send(fixture, .subagentStart, subagent: "a31")
        let outer = try await makeCopy(fixture, name: "agent-a31", in: workspace.path, tab: tab)
        send(fixture, .subagentStart, subagent: "a32")
        let inner = try await makeCopy(fixture, name: "agent-a32", in: URL(filePath: outer), tab: tab)
        try disk.write("inner.txt", "inner\n", in: URL(filePath: inner))
        try await disk.commitAll("Add inner.txt", in: URL(filePath: inner))
        try await disk.git("worktree", "remove", "--force", outer, in: disk.repo())
        await project.refreshGit()
        let model = try #require(copy(fixture, at: inner))
        #expect(model.parentPath.map(PathKey.normalized) == PathKey.normalized(workspace.path))

        send(fixture, .subagentStop, subagent: "a32")
        #expect(await settled(fixture))
        #expect(disk.exists(URL(filePath: inner)))
        try await disk.git("merge", "--quiet", "--no-edit", "drakkar/agent-a32", in: workspace.path)
        await project.refreshGit()
        #expect(await eventually { !disk.exists(URL(filePath: inner)) })
    }

    @Test("A claude in a tab of an agent's copy puts its copies where its workspace's go")
    func copyTabCopies() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "scoped")
        let workspaceTab = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        let agents = try #require(
            project.worktrees.workspaceEnvironment(of: workspaceTab)[WorkspaceEnvironment.agentWorktrees]
        )
        let path = try await makeCopy(fixture, name: "agent-a33", in: workspace.path, tab: workspaceTab)
        await project.refreshGit()
        let model = try #require(copy(fixture, at: path))
        let tab = project.tabState.addTab(in: model.path, kind: .shell, start: nil)

        #expect(project.worktrees.workspaceEnvironment(of: tab)[WorkspaceEnvironment.agentWorktrees] == agents)
    }

    @Test("Another Drakkar's clean copy stays: neither its stop nor opening the project nor Clean up removes it")
    func otherDrakkarsCopyStays() async throws {
        let fixture = try await fixture()
        let other = try WorktreeHooks.write(
            in: fixture.disk.base.appending(path: "other-support", directoryHint: .isDirectory)
        )
        let foreign = Fixture(
            disk: fixture.disk,
            project: fixture.project,
            tab: fixture.tab,
            agent: fixture.agent,
            scripts: other
        )
        let path = try await makeCopy(foreign, name: "agent-a34", session: "0b7a9f1e-dead-4bee-8000-000000000005")
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a34")
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        let plan = await fixture.project.agentCopies.planCleanup(under: fixture.project.main.path)
        #expect(plan?.going.isEmpty ?? true)

        await fixture.disk.relaunch()
        let reopened = try #require(fixture.disk.app.appWindows.projects.first)
        #expect(await eventually { reopened.watch.refreshTask == nil && reopened.agentCopies.removalCheckTask == nil })
        #expect(fixture.disk.exists(URL(filePath: path)))
    }

    @Test("A copy without commits goes with its branch after its parent switched to a branch without its base")
    func branchGoesAfterParentSwitched() async throws {
        let fixture = try await fixture()
        let disk = fixture.disk
        try disk.write("second.txt", "second\n", in: disk.repo())
        try await disk.commitAll("Add second.txt", in: disk.repo())
        send(fixture, .subagentStart, subagent: "a35")
        let path = try await makeCopy(fixture, name: "agent-a35")
        try await disk.git("checkout", "--quiet", "-b", "older", "HEAD~1", in: disk.repo())
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: "a35")
        #expect(await eventually { !disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-a35"))
    }

    @Test("Merge refuses a branch that adds .claude as a link, which would replace the target's ignored .claude/")
    func mergeRefusesAgentRootLink() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        try await ignoreAgentFiles(fixture)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "linked-root")
        // An agent's copy committed its link and the workspace merged that branch from the terminal.
        try FileManager.default.removeItem(at: workspace.path.appending(path: ".claude"))
        try FileManager.default.createSymbolicLink(
            at: workspace.path.appending(path: ".claude"),
            withDestinationURL: disk.repo().appending(path: ".claude")
        )
        try await disk.git("add", "--force", ".claude", in: workspace.path)
        try await disk.git("commit", "--quiet", "-m", "Add the link", in: workspace.path)
        await project.refreshGit()
        let review = disk.center.store(for: project)

        await review.finish.beginMerge(workspace)
        guard case .merge(let facts)? = review.dialog else {
            Issue.record("expected the Merge dialog, got \(String(describing: review.dialog))")
            return
        }
        #expect(facts.refusal?.reason.contains(".claude") == true)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(read(Self.skill, in: disk.repo()) == "one\n")
        let main = try FileManager.default.attributesOfItem(atPath: disk.repo().appending(path: ".claude").path)
        #expect(main[.type] as? FileAttributeType == .typeDirectory)
    }

    @Test("claude -w of a name used before reuses its copy, which then belongs to the new session, pane and Drakkar")
    func reusedCopyFollowsNewSession() async throws {
        let fixture = try await fixture()
        let other = try WorktreeHooks.write(
            in: fixture.disk.base.appending(path: "other-support", directoryHint: .isDirectory)
        )
        let foreign = Fixture(
            disk: fixture.disk,
            project: fixture.project,
            tab: fixture.tab,
            agent: fixture.agent,
            scripts: other
        )
        let first = try await makeCopy(foreign, name: "again")
        let tab = fixture.project.tabState.addTab(in: fixture.project.main.path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        let session = "9a8b7c6d-0000-4e5f-8a9b-000000000006"
        var environment = fixture.project.worktrees.workspaceEnvironment(of: tab)
        environment[DrakkarEnvironment.agentID] = pane.agentID
        let second = try await makeCopy(fixture, name: "again", session: session, environment: environment)
        #expect(PathKey.normalized(URL(filePath: first)) == PathKey.normalized(URL(filePath: second)))
        await fixture.project.refreshGit()
        let model = try #require(copy(fixture, at: second))
        let marker = try #require(fixture.project.agentCopies.subagentMarker(of: model))
        #expect(marker.sessionID == session)
        #expect(marker.paneID == pane.agentID)
        #expect(!fixture.project.agentCopies.isOtherDrakkars(marker))
    }

    @Test("Opening the project sweeps the clean copies an earlier run left")
    func sweptAtLoad() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "a5")
        let path = try await makeCopy(fixture, name: "agent-a5")
        await fixture.disk.relaunch()
        let reopened = try #require(fixture.disk.app.appWindows.projects.first)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(
            await eventually {
                reopened.agentWorktrees.values.joined().allSatisfy { $0.path.lastPathComponent != "agent-a5" }
            }
        )
    }
}
