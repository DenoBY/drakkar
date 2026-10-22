import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A project folder on disk with a `.drakkar/workspace.json` whose setup needs approval.
private func folderWithSetup() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "drakkar-children-\(UUID().uuidString)", directoryHint: .isDirectory)
    let folder = root.appending(path: ".drakkar", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"setup": "make up"}"#.utf8).write(to: folder.appending(path: "workspace.json"))
    return root
}

@Suite("Child workspaces an agent asks for", .serialized)
@MainActor
struct ChildWorkspaceTests {
    /// The repositories, the project and the workspace whose agent asks.
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let parent: WorkspaceModel
    }

    /// A repository on disk with the app started and one workspace `feature/login-redirect` holding a commit.
    private func parentOnDisk() async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "login-redirect")
        try disk.write("redirect.txt", "parent work\n", in: parent.path)
        try await disk.commitAll("parent work", in: parent.path)
        return Fixture(disk: disk, project: project, parent: parent)
    }

    private func created(_ results: [ChildWorkspaceResult]) throws -> [ChildWorkspace] {
        try results.map { result in
            switch result {
            case .success(let child): return child
            case .failure(let failure): throw failure
            }
        }
    }

    @Test("Three tasks make three children from the parent's branch, with markers, nesting and background tabs")
    func threeChildren() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        let activeBefore = try #require(project.activeTabID)
        let results = await project.newChildWorkspaces(
            parent: parent,
            requests: [
                ChildWorkspaceRequest(task: "Build the login form", name: "Login Form", type: "feature"),
                ChildWorkspaceRequest(task: "Retry the token refresh", name: "token-refresh", type: "fix"),
                ChildWorkspaceRequest(task: "Document the API", name: "api-docs", type: "nonsense"),
            ]
        )
        let children = try created(results)
        #expect(children.map(\.branch) == ["feature/login-form", "fix/token-refresh", "feature/api-docs"])
        #expect(children.map(\.name) == ["login-form", "token-refresh", "api-docs"])
        let parentTip = try await disk.git("rev-parse", "HEAD", in: parent.path)
        for child in children {
            #expect(try await disk.git("rev-parse", "HEAD", in: child.workspace.path) == parentTip)
            let marker = try #require(try await WorktreeMarkerStore(git: disk.client).read(in: child.workspace.path))
            #expect(
                marker.parent.map { DiskWorkspaces.realPath(URL(filePath: $0)) } == DiskWorkspaces.realPath(parent.path)
            )
            #expect(marker.parentBranch == "feature/login-redirect")
            #expect(marker.base == "feature/login-redirect")
            #expect(marker.createdBy == .agent)
            #expect(child.workspace.createdBy == .agent)
            #expect(child.workspace.parentBranch == "feature/login-redirect")
        }
        #expect(Set(project.children(of: parent).map(\.path)) == Set(children.map(\.workspace.path)))
        #expect(project.topLevelWorkspaces.map(\.path) == [parent.path])
        #expect(project.workspaces.count == 4)
        #expect(project.defaultBase(of: children[0].workspace) == "feature/login-redirect")
        #expect(project.mergeTarget(of: children[0].workspace).folder == parent.path)

        #expect(project.activeTabID == activeBefore)
        let tab = try #require(project.tabs(for: children[0].workspace).first)
        #expect(tab.customTitle == "login-form")
        #expect(tab.isOpen)
        #expect(children.allSatisfy { $0.stage == .agentStarted })
        #expect(
            await eventually { tab.agentPane?.command?.command?.hasSuffix(" -- 'Build the login form'") == true }
        )
    }

    @Test("A name taken by a branch, a workspace, the batch, main or a ws-N fails that request; the others are made")
    func nameCollisions() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        try await disk.git("branch", "feature/search", in: disk.repo())
        let results = await project.newChildWorkspaces(
            parent: parent,
            requests: [
                ChildWorkspaceRequest(task: "One", name: "search", type: "feature"),
                ChildWorkspaceRequest(task: "Two", name: "search", type: "fix"),
                ChildWorkspaceRequest(task: "Three", name: "search", type: "fix"),
                ChildWorkspaceRequest(task: "Four", name: "login-redirect", type: "fix"),
                ChildWorkspaceRequest(task: "Five", name: "Main", type: "fix"),
                ChildWorkspaceRequest(task: "Six", name: "ws-12", type: "fix"),
            ]
        )
        let conflicts: [ChildNameConflict?] = results.map { result in
            if case .failure(.nameTaken(_, let conflict)) = result { conflict } else { nil }
        }
        #expect(
            conflicts == [
                .branch("feature/search", project: "repo"), nil, .sameCall, .workspace(project: "repo"),
                .mainCheckout, .numbered,
            ]
        )
        guard case .success(let child) = results[1] else {
            Issue.record("expected the second request made, got \(results[1])")
            return
        }
        #expect(child.name == "search" && child.branch == "fix/search")
        #expect(project.workspaces.count == 2)
    }

    @Test("Base main starts from the main branch; the child stays under its parent")
    func baseMain() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        let results = await project.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "Clean up", name: "cleanup", type: "chore", base: .main)]
        )
        let child = try #require(try created(results).first)
        let mainTip = try await disk.git("rev-parse", "main", in: disk.repo())
        #expect(try await disk.git("rev-parse", "HEAD", in: child.workspace.path) == mainTip)
        #expect(project.children(of: parent).count == 1)
    }

    @Test("Agents' workspaces turned off in Settings: every task fails as disabled, nothing is made")
    func disabled() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        var settings = disk.app.settings
        settings.agentsCanCreateWorkspaces = false
        await disk.app.saveSettings(settings)
        let results = await project.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "x", name: "x"), ChildWorkspaceRequest(task: "y", name: "y")]
        )
        for result in results {
            guard case .failure(.disabled) = result else {
                Issue.record("expected disabled, got \(result)")
                continue
            }
        }
        #expect(project.workspaces.count == 1)
    }

    @Test("Also in a project that is not open fails that task only")
    func unknownProject() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        let results = await project.newChildWorkspaces(
            parent: parent,
            requests: [
                ChildWorkspaceRequest(task: "x", name: "pair", alsoIn: "frontend"),
                ChildWorkspaceRequest(task: "y", name: "single"),
            ]
        )
        guard case .failure(.unknownProject("frontend")) = results[0] else {
            Issue.record("expected unknownProject, got \(results[0])")
            return
        }
        if case .failure(let failure) = results[1] {
            Issue.record("the other task failed: \(failure.message)")
        }
        // The repositories live as long as the fixture.
        withExtendedLifetime(disk) {}
    }

    @Test("After a relaunch the children are read from their markers and nested again")
    func nestingFromMarkers() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        _ = try created(
            await project.newChildWorkspaces(
                parent: parent,
                requests: [ChildWorkspaceRequest(task: "Build the form", name: "form", type: "feature")]
            )
        )
        await disk.relaunch()
        let reopened = try #require(disk.app.project(at: disk.repo()))
        await reopened.refreshGit()
        let newParent = try #require(reopened.workspaces.first { $0.branch == "feature/login-redirect" })
        let child = try #require(reopened.children(of: newParent).first)
        #expect(child.branch == "feature/form")
        #expect(child.task == "Build the form")
        #expect(child.createdBy == .agent)
        #expect(child.parentBranch == "feature/login-redirect")
        #expect(child.parentPath == newParent.path)
        #expect(reopened.parentWorkspace(of: child) === newParent)
        #expect(reopened.topLevelWorkspaces.map(\.path) == [newParent.path])
    }

    @Test("A child whose parent is gone becomes top-level and is measured against the main branch")
    func parentGone() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        let child = try #require(
            try created(
                await project.newChildWorkspaces(
                    parent: parent,
                    requests: [ChildWorkspaceRequest(task: "Build the form", name: "form", type: "feature")]
                )
            ).first
        ).workspace
        try await disk.git("worktree", "remove", "--force", parent.path.path(percentEncoded: false), in: disk.repo())
        await project.refreshGit()
        project.forgetMissing(parent)
        await project.refreshGit()
        #expect(project.workspaces.map(\.path) == [child.path])
        #expect(project.topLevelWorkspaces.map(\.path) == [child.path])
        #expect(project.childWorkspaces.isEmpty)
        #expect(child.parentPath == nil)
        #expect(child.parentBranch == "feature/login-redirect")
        #expect(project.defaultBase(of: child) == "main")
    }

    @Test("A workspace made later where a deleted parent was is not the child's parent: its marker id differs")
    func parentPathReused() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        let child = try #require(
            try created(
                await project.newChildWorkspaces(
                    parent: parent,
                    requests: [ChildWorkspaceRequest(task: "Build the form", name: "form", type: "feature")]
                )
            ).first
        ).workspace
        await project.refreshGit()
        let parentID = try #require(parent.markerID)
        #expect(child.markerParentID == parentID)
        #expect(project.parentWorkspace(of: child) === parent)

        let path = parent.path
        try await disk.git("worktree", "remove", "--force", path.path(percentEncoded: false), in: disk.repo())
        await project.refreshGit()
        project.forgetMissing(parent)
        await project.refreshGit()
        let newcomer = try await disk.newWorkspace(in: project, type: "feature", name: "other-task")
        try #require(PathKey.normalized(newcomer.path) == PathKey.normalized(path))
        #expect(newcomer.markerID != parentID)
        #expect(project.children(of: newcomer).isEmpty)
        #expect(child.parentPath == nil)
        #expect(project.parentWorkspace(of: child) == nil)
        #expect(!project.mergeTarget(of: child).isParent)
        #expect(project.defaultBase(of: child) == "main")
    }

    @Test("A linked parent's children are pairs, each half from its parent half")
    func linkedParent() async throws {
        let disk = try await DiskWorkspaces(repositories: ["backend", "frontend"])
        await disk.app.start(launchDirectory: nil)
        let backend = await disk.open(disk.repo("backend"))
        let frontend = await disk.open(disk.repo("frontend"))
        await backend.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                alsoIn: [AlsoIn(projectRoot: disk.repo("frontend"))]
            )
        )
        await backend.refreshGit()
        await frontend.refreshGit()
        let parent = try #require(backend.workspaces.first)
        let parentHalf = try #require(frontend.workspaces.first)
        try disk.write("api.txt", "api\n", in: parent.path)
        try await disk.commitAll("backend work", in: parent.path)
        try disk.write("ui.txt", "ui\n", in: parentHalf.path)
        try await disk.commitAll("frontend work", in: parentHalf.path)

        let results = await backend.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "Build the form", name: "form", type: "feature")]
        )
        let child = try #require(try created(results).first)
        let otherHalf = try #require(child.linkedPaths.first)
        #expect(child.branch == "feature/form")
        #expect(child.workspace.linkID != nil)
        #expect(
            try await disk.git("rev-parse", "HEAD", in: child.workspace.path)
                == (try await disk.git("rev-parse", "HEAD", in: parent.path))
        )
        #expect(
            try await disk.git("rev-parse", "HEAD", in: otherHalf)
                == (try await disk.git("rev-parse", "HEAD", in: parentHalf.path))
        )
        let marker = try #require(try await WorktreeMarkerStore(git: disk.client).read(in: otherHalf))
        #expect(
            marker.parent.map { DiskWorkspaces.realPath(URL(filePath: $0)) } == DiskWorkspaces.realPath(parentHalf.path)
        )
        #expect(marker.task == "Build the form")
        #expect(marker.createdBy == .agent)
        #expect(backend.children(of: parent).map(\.path) == [child.workspace.path])
        await frontend.refreshGit()
        #expect(frontend.children(of: parentHalf).count == 1)
    }

    @Test("Also in an open project makes a new pair for a parent that is not linked")
    func alsoInOpenProject() async throws {
        let disk = try await DiskWorkspaces(repositories: ["backend", "frontend"])
        await disk.app.start(launchDirectory: nil)
        let backend = await disk.open(disk.repo("backend"))
        _ = await disk.open(disk.repo("frontend"))
        let parent = try await disk.newWorkspace(in: backend, type: "feature", name: "login")
        let results = await backend.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "Pair", name: "pair", type: "feature", alsoIn: "frontend")]
        )
        let child = try #require(try created(results).first)
        #expect(child.linkedPaths.count == 1)
        #expect(
            try await disk.git("rev-parse", "--abbrev-ref", "HEAD", in: try #require(child.linkedPaths.first))
                == "feature/pair"
        )
    }

    @Test("A setup that needs approval asks once for the batch; the agents start with their tasks after Run")
    func setupApproval() async throws {
        let harness = Harness(root: try folderWithSetup())
        let project = await harness.open()
        let commands = try #require(project.workspaceSettings().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        let shell = project.addTab(in: project.main.path, kind: .shell, start: nil)
        let results = await project.newChildWorkspaces(
            parent: project.main,
            requests: [
                ChildWorkspaceRequest(task: "One", name: "one", type: "feature"),
                ChildWorkspaceRequest(task: "Two", name: "two", type: "fix"),
            ]
        )
        let children = try created(results)
        #expect(children.allSatisfy { $0.stage == .waitingForSetupApproval })
        #expect(project.setupApprovals.count == 1)
        #expect(project.workspaces.allSatisfy { project.tab(for: $0) == nil })
        #expect(project.topLevelWorkspaces.count == 2)

        await project.approveSetup(hash: try #require(project.setupApproval).hash)
        #expect(project.activeTabID == shell.id)
        for (child, task) in zip(children, ["One", "Two"]) {
            let tab = try #require(project.tab(for: child.workspace))
            #expect(tab.customTitle == child.name)
            #expect(await eventually { tab.agentPane?.command?.command?.hasSuffix(" -- \(task)") == true })
        }
    }

    // MARK: - Repositories of a linked parent

    private struct LinkedFixture {
        let disk: DiskWorkspaces
        let backend: ProjectStore
        let frontend: ProjectStore
        /// The backend half of the parent.
        let parent: WorkspaceModel
    }

    /// Open backend and frontend with a linked parent `feature/login` across both.
    private func linkedParentOnDisk() async throws -> LinkedFixture {
        let disk = try await DiskWorkspaces(repositories: ["backend", "frontend"])
        await disk.app.start(launchDirectory: nil)
        let backend = await disk.open(disk.repo("backend"))
        let frontend = await disk.open(disk.repo("frontend"))
        await backend.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                alsoIn: [AlsoIn(projectRoot: disk.repo("frontend"))]
            )
        )
        await backend.refreshGit()
        await frontend.refreshGit()
        return LinkedFixture(
            disk: disk,
            backend: backend,
            frontend: frontend,
            parent: try #require(backend.workspaces.first)
        )
    }

    @Test("repos of a linked parent: one makes a plain child there, both a pair, an unknown name fails")
    func linkedRepos() async throws {
        let fixture = try await linkedParentOnDisk()
        let (disk, backend, frontend, parent) = (fixture.disk, fixture.backend, fixture.frontend, fixture.parent)
        let parentHalf = try #require(frontend.workspaces.first)
        let results = await backend.newChildWorkspaces(
            parent: parent,
            requests: [
                ChildWorkspaceRequest(task: "API", name: "api", type: "feature", repos: ["backend"]),
                ChildWorkspaceRequest(task: "Both", name: "both", type: "feature", repos: ["frontend", "backend"]),
                ChildWorkspaceRequest(task: "UI", name: "ui", type: "feature", repos: ["frontend"]),
                ChildWorkspaceRequest(task: "Other", name: "other", type: "feature", repos: ["mobile"]),
            ]
        )
        let api = try #require(try? results[0].get())
        #expect(api.linkedPaths.isEmpty)
        #expect(api.workspace.linkID == nil)
        #expect(backend.children(of: parent).contains { $0 === api.workspace })

        let both = try #require(try? results[1].get())
        #expect(both.linkedPaths.count == 1)

        let ui = try #require(try? results[2].get())
        #expect(ui.linkedPaths.isEmpty)
        #expect(ui.branch == "feature/ui")
        #expect(frontend.workspaces.contains { $0 === ui.workspace })
        #expect(!backend.workspaces.contains { $0 === ui.workspace })
        #expect(frontend.children(of: parentHalf).contains { $0 === ui.workspace })
        #expect(
            try await disk.git("rev-parse", "HEAD", in: ui.workspace.path)
                == (try await disk.git("rev-parse", "HEAD", in: parentHalf.path))
        )
        #expect(frontend.tabs(for: ui.workspace).first?.agentPane != nil)

        guard case .failure(.unknownRepository("mobile", let valid)) = results[3] else {
            Issue.record("expected unknownRepository, got \(results[3])")
            return
        }
        #expect(valid == ["backend", "frontend"])
    }

    @Test("A merged linked child goes with both halves only when each half is merged and clean")
    func linkedMergedChild() async throws {
        let fixture = try await linkedParentOnDisk()
        let (disk, backend, frontend, parent) = (fixture.disk, fixture.backend, fixture.frontend, fixture.parent)
        let results = await backend.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "Form", name: "form", type: "feature")]
        )
        let child = try #require(try? results[0].get())
        let otherHalf = try #require(child.linkedPaths.first)
        await frontend.refreshGit()
        try disk.write("api.txt", "api\n", in: child.workspace.path)
        try await disk.commitAll("api", in: child.workspace.path)
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge", "feature/form", in: parent.path)
        try disk.write("wip.txt", "wip\n", in: otherHalf)
        let pane = try #require(backend.tabs(for: child.workspace).first?.agentPane)
        disk.app.handle(HookEvent(name: .stop, sessionID: "child", agentID: pane.agentID))
        #expect(await eventuallyOnDisk { child.workspace.isMerged })
        #expect(await eventuallyOnDisk { backend.mergeCheckTask == nil })
        #expect(backend.workspaces.contains { $0 === child.workspace })

        try FileManager.default.removeItem(at: otherHalf.appending(path: "wip.txt"))
        disk.app.handle(HookEvent(name: .stop, sessionID: "child", agentID: pane.agentID))
        // Either half's check may get there first; the other then finds the child claimed and leaves it.
        #expect(await eventuallyOnDisk { (backend.notice ?? frontend.notice) != nil })
        guard case .removedMerged(let title, _) = backend.notice ?? frontend.notice else {
            Issue.record("expected the removal notice, got \(String(describing: backend.notice ?? frontend.notice))")
            return
        }
        #expect(backend.notice == nil || frontend.notice == nil)
        #expect(title == "form merged into login · removed")
        #expect(!disk.exists(child.workspace.path))
        #expect(!disk.exists(otherHalf))
        #expect(disk.app.links.isEmpty || disk.app.link(of: child.workspace) == nil)
    }

    /// Which removal of a merged linked child stops: the first or the second half's.
    private enum StoppingHalf: Int {
        case first = 1
        case second = 2
    }

    @Test("A merged linked child whose second half stops gets the first back, stays linked and reads not removed")
    func linkedMergedChildSecondHalfStops() async throws {
        try await linkedMergedChildStops(at: .second)
    }

    @Test("A merged linked child whose first half stops stays whole and linked and reads not removed")
    func linkedMergedChildFirstHalfStops() async throws {
        try await linkedMergedChildStops(at: .first)
    }

    /// Merges a linked child and lets its removal stop at `stopping`: a file shows up in that half
    /// right before its plan runs, as an agent's late write would.
    private func linkedMergedChildStops(at stopping: StoppingHalf) async throws {
        let fixture = try await linkedParentOnDisk()
        let (disk, backend, frontend, parent) = (fixture.disk, fixture.backend, fixture.frontend, fixture.parent)
        let results = await backend.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "Form", name: "form", type: "feature")]
        )
        let child = try #require(try? results[0].get())
        let childPath = child.workspace.path
        let otherHalf = try #require(child.linkedPaths.first)
        await frontend.refreshGit()
        let link = try #require(disk.app.link(of: child.workspace))
        try disk.write("api.txt", "api\n", in: childPath)
        try await disk.commitAll("api", in: childPath)
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge", "feature/form", in: parent.path)
        let removals = Mutex(0)
        disk.removals.beforeRemove.withLock {
            $0 = { project in
                let count = removals.withLock { count in
                    count += 1
                    return count
                }
                guard count == stopping.rawValue else { return }
                let half = project.lastPathComponent == "backend" ? childPath : otherHalf
                try? "late\n".write(to: half.appending(path: "late.txt"), atomically: true, encoding: .utf8)
            }
        }
        let pane = try #require(backend.tabs(for: child.workspace).first?.agentPane)
        disk.app.handle(HookEvent(name: .stop, sessionID: "child", agentID: pane.agentID))
        #expect(await eventuallyOnDisk { (backend.notice ?? frontend.notice) != nil })
        let notRemoved = ProjectNotice.failure(
            title: "form merged into login · not removed",
            detail: "Delete it from Review."
        )
        #expect((backend.notice ?? frontend.notice) == notRemoved)
        #expect(removals.withLock { $0 } == stopping.rawValue)
        #expect(disk.exists(childPath))
        #expect(disk.exists(otherHalf))
        // The parent's link and the child's again.
        #expect(disk.app.links.count == 2)
        #expect(disk.app.links.contains { $0.id == link.id })
        let markers = WorktreeMarkerStore(git: disk.client)
        #expect(try await markers.read(in: childPath)?.linkID == link.id)
        #expect(try await markers.read(in: otherHalf)?.linkID == link.id)
        await backend.refreshGit()
        await frontend.refreshGit()
        let keys = Set([childPath, otherHalf].map(PathKey.normalized))
        let halves = [backend, frontend].flatMap { $0.workspaces.filter { keys.contains(PathKey.normalized($0.path)) } }
        #expect(halves.count == 2)
        #expect(halves.allSatisfy { $0.linkID == link.id })
    }
}
