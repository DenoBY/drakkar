import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A project folder on disk with a `.drakkar/workspace/workspace.json` whose setup needs approval.
private func folderWithSetup() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "drakkar-children-\(UUID().uuidString)", directoryHint: .isDirectory)
    let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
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
        let results = await project.creations.newChildWorkspaces(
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
            let marker = try #require(try await TestMarkers(git: disk.client).read(in: child.workspace.path))
            #expect(
                marker.parent.map { PathKey.real(URL(filePath: $0)) } == PathKey.real(parent.path)
            )
            #expect(marker.parentBranch == "feature/login-redirect")
            #expect(marker.base == "feature/login-redirect")
            #expect(marker.createdBy == .agent)
            #expect(child.workspace.record.createdBy == .agent)
            #expect(child.workspace.record.parentBranch == "feature/login-redirect")
        }
        #expect(Set(project.children(of: parent).map(\.path)) == Set(children.map(\.workspace.path)))
        #expect(project.topLevelWorkspaces.map(\.path) == [parent.path])
        #expect(project.workspaces.count == 4)
        #expect(project.worktrees.defaultBase(of: children[0].workspace) == "feature/login-redirect")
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
        let results = await project.creations.newChildWorkspaces(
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

    @Test("A name whose branch a workspace deleted moments ago holds in the trash says so, and is free after its purge")
    func nameOfTrashedWorkspace() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        let request = ChildWorkspaceRequest(task: "Blocks", name: "blocks", type: "feature")
        let made = await project.creations.newChildWorkspaces(parent: parent, requests: [request])
        let first = try #require(try created(made).first)
        project.tabState.rename(first.workspace, to: "blocks-constructor")
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(first.workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)

        let refused = await project.creations.newChildWorkspaces(parent: parent, requests: [request])
        guard case .failure(.nameTaken(_, .trashedBranch(let branch, let name, let holder))) = refused.first else {
            Issue.record("expected the branch held in the trash, got \(refused)")
            return
        }
        #expect(branch == "feature/blocks" && name == "repo")
        #expect(holder.workspace == "blocks-constructor")
        let left = try #require(holder.undoLeft)
        #expect(left > .zero && left <= TrashKeeper.undoWindow)

        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try created(await project.creations.newChildWorkspaces(parent: parent, requests: [request])).count == 1)
    }

    @Test("Base main starts from the main branch; the child stays under its parent")
    func baseMain() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        let results = await project.creations.newChildWorkspaces(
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
        await disk.app.appSettings.save(settings)
        let results = await project.creations.newChildWorkspaces(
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

    @Test("After a relaunch the children are read from their markers and nested again")
    func nestingFromMarkers() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        _ = try created(
            await project.creations.newChildWorkspaces(
                parent: parent,
                requests: [ChildWorkspaceRequest(task: "Build the form", name: "form", type: "feature")]
            )
        )
        await disk.relaunch()
        let reopened = try #require(disk.app.appWindows.project(at: disk.repo()))
        await reopened.refreshGit()
        let newParent = try #require(reopened.workspaces.first { $0.branch == "feature/login-redirect" })
        let child = try #require(reopened.children(of: newParent).first)
        #expect(child.branch == "feature/form")
        #expect(child.record.task == "Build the form")
        #expect(child.record.createdBy == .agent)
        #expect(child.record.parentBranch == "feature/login-redirect")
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
                await project.creations.newChildWorkspaces(
                    parent: parent,
                    requests: [ChildWorkspaceRequest(task: "Build the form", name: "form", type: "feature")]
                )
            ).first
        ).workspace
        try await disk.git("worktree", "remove", "--force", parent.path.path(percentEncoded: false), in: disk.repo())
        await project.refreshGit()
        await project.worktrees.forgetMissing(parent)
        await project.refreshGit()
        #expect(project.workspaces.map(\.path) == [child.path])
        #expect(project.topLevelWorkspaces.map(\.path) == [child.path])
        #expect(project.childWorkspaces.isEmpty)
        #expect(child.parentPath == nil)
        #expect(child.record.parentBranch == "feature/login-redirect")
        #expect(project.worktrees.defaultBase(of: child) == "main")
    }

    @Test("A workspace typed later at a deleted parent's folder is not the child's parent: its marker id differs")
    func parentPathReused() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        let child = try #require(
            try created(
                await project.creations.newChildWorkspaces(
                    parent: parent,
                    requests: [ChildWorkspaceRequest(task: "Build the form", name: "form", type: "feature")]
                )
            ).first
        ).workspace
        await project.refreshGit()
        let parentID = try #require(parent.record.id)
        #expect(child.record.parentID == parentID)
        #expect(project.parentWorkspace(of: child) === parent)

        let path = parent.path
        try await disk.git("worktree", "remove", "--force", path.path(percentEncoded: false), in: disk.repo())
        await project.refreshGit()
        await project.worktrees.forgetMissing(parent)
        await project.refreshGit()
        let layout = try #require(project.watch.worktreeLayout)
        _ = try await project.services.worktrees.create(
            WorkspaceOptions(name: path.lastPathComponent, base: "main", branch: "feature/other-task"),
            in: project.project.root,
            layout: layout,
            preferences: ProjectPreferences(root: project.project.root),
            progress: nil
        )
        await project.refreshGit()
        let key = PathKey.normalized(path)
        let newcomer = try #require(project.workspaces.first { PathKey.normalized($0.path) == key })
        #expect(newcomer.record.id != parentID)
        #expect(project.children(of: newcomer).isEmpty)
        #expect(child.parentPath == nil)
        #expect(project.parentWorkspace(of: child) == nil)
        #expect(!project.mergeTarget(of: child).isParent)
        #expect(project.worktrees.defaultBase(of: child) == "main")
    }

    @Test("A setup that needs approval asks once for the batch; the agents start with their tasks after Run")
    func setupApproval() async throws {
        let harness = Harness(root: try folderWithSetup())
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        let shell = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)
        let results = await project.creations.newChildWorkspaces(
            parent: project.main,
            requests: [
                ChildWorkspaceRequest(task: "One", name: "one", type: "feature"),
                ChildWorkspaceRequest(task: "Two", name: "two", type: "fix"),
            ]
        )
        let children = try created(results)
        #expect(children.allSatisfy { $0.stage == .waitingForSetupApproval })
        #expect(project.setups.approvals.count == 1)
        #expect(project.workspaces.allSatisfy { project.tabState.tab(for: $0) == nil })
        #expect(project.topLevelWorkspaces.count == 2)

        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        #expect(project.activeTabID == shell.id)
        for (child, task) in zip(children, ["One", "Two"]) {
            let tab = try #require(project.tabState.tab(for: child.workspace))
            #expect(tab.customTitle == child.name)
            #expect(await eventually { tab.agentPane?.command?.command?.hasSuffix(" -- \(task)") == true })
        }
    }

    @Test("A merged child whose removal stops stays where it was and reads not removed")
    func mergedChildStops() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        let results = await project.creations.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "Form", name: "form", type: "feature")]
        )
        let child = try #require(try created(results).first)
        let childPath = child.workspace.path
        try disk.write("form.txt", "form\n", in: childPath)
        try await disk.commitAll("form", in: childPath)
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge", "feature/form", in: parent.path)
        // A file shows up right before the plan runs, as an agent's late write would.
        disk.removals.beforeRemove.withLock {
            $0 = { _ in
                try? "late\n".write(to: childPath.appending(path: "late.txt"), atomically: true, encoding: .utf8)
            }
        }
        let pane = try #require(project.tabs(for: child.workspace).first?.agentPane)
        #expect(await eventually { pane.command != nil })
        disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        #expect(await eventually { project.notice != nil })
        #expect(
            project.notice
                == .failure(title: "form merged into login-redirect · not removed", detail: "Delete it from Review.")
        )
        #expect(disk.exists(childPath))
        #expect(disk.exists(childPath.appending(path: "late.txt")))
    }
}
