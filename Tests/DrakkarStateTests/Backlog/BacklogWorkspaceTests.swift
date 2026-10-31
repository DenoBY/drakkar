import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// The tasks of workspaces that are merged, deleted and brought back, on real repositories.
@MainActor
@Suite("Backlog tasks of workspaces end to end", .serialized, .timeLimit(.minutes(2)))
struct BacklogWorkspaceTests {
    /// The project's backlog, read, with one task in progress in `workspace`.
    private func backlog(
        of project: ProjectStore,
        workingIn workspace: WorkspaceModel,
        projects: [String] = []
    ) async throws -> BacklogStore {
        let backlog = try #require(project.rootBacklog)
        await backlog.load()
        try backlog.add(title: "Show the Todo count", projects: projects)
        try backlog.take(1, link: project.backlogLink(of: workspace))
        return backlog
    }

    /// Commits a file in `folder` and lets the project read it.
    private func commit(_ file: String, in folder: URL, _ project: ProjectStore, _ disk: DiskWorkspaces) async throws {
        try disk.write(file, "\(file)\n", in: folder)
        try await disk.commitAll("Add \(file)", in: folder)
        await project.refreshGit()
    }

    /// Deletes `workspace` through the dialog and returns the notice's Undo.
    private func delete(_ workspace: WorkspaceModel, in review: ReviewStore) async throws -> DeleteUndo {
        await review.beginDelete(workspace)
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        choice.deleteBranch = .force
        await review.runDelete(choice: choice)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            throw CancellationError()
        }
        return undo
    }

    // MARK: - Merge

    @Test("Merge in Review into main makes the task done with the merge commit")
    func mergedInReview() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let backlog = try await backlog(of: project, workingIn: workspace)
        try await commit("count.txt", in: workspace.path, project, disk)
        let review = disk.center.store(for: project)
        await review.beginMerge(workspace)
        await review.runMerge(.mergeCommit, deleteAfter: true)
        let task = try #require(backlog.task(1))
        #expect(task.status == .done)
        #expect(task.commit == (try await disk.git("rev-parse", "main", in: disk.repo())))
        #expect(task.doneAt != nil)
    }

    @Test("An agent's merge_workspace into main makes the task done too")
    func mergedByAgent() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let backlog = try await backlog(of: project, workingIn: workspace)
        try await commit("count.txt", in: workspace.path, project, disk)
        let review = disk.center.store(for: project)
        _ = await review.mergeForAgent(workspace, deleteAfter: false, title: nil, caller: "pane")
        #expect(backlog.task(1)?.status == .done)
        #expect(backlog.task(1)?.commit == (try await disk.git("rev-parse", "main", in: disk.repo())))
    }

    @Test("Merge of a child into its parent workspace moves the task to the parent; it stays in progress")
    func mergedIntoParent() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "parent")
        await project.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "child",
                base: parent.branch,
                agent: .shell,
                parent: parent.path,
                parentBranch: parent.branch
            )
        )
        await project.refreshGit()
        let child = try #require(project.workspaces.first { $0.branch == "feature/child" })
        let backlog = try await backlog(of: project, workingIn: child)
        try await commit("child.txt", in: child.path, project, disk)
        let review = disk.center.store(for: project)
        await review.beginMerge(child)
        await review.runMerge(.mergeCommit, deleteAfter: false)
        let task = try #require(backlog.task(1))
        #expect(task.status == .inProgress)
        #expect(task.link?.workspace?.path == PathKey.normalized(parent.path))
    }

    // MARK: - Delete

    @Test("Delete sends the task back to Todo; Undo puts it in progress in the workspace again; the purge forgets it")
    func deleteAndUndo() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let path = PathKey.normalized(workspace.path)
        let backlog = try await backlog(of: project, workingIn: workspace)
        let review = disk.center.store(for: project)

        let undo = try await delete(workspace, in: review)
        var task = try #require(backlog.task(1))
        #expect(task.status == .todo)
        #expect(task.link == nil)
        #expect(task.deletion?.batch == undo.batch)

        await review.undoDelete(undo)
        task = try #require(backlog.task(1))
        #expect(task.status == .inProgress)
        #expect(task.link?.workspace?.path == path)
        #expect(backlog.isHeld(task))

        let again = try await delete(try #require(project.workspaces.first), in: review)
        #expect(backlog.task(1)?.deletion?.batch == again.batch)
        await disk.app.trash.purgeWaiting()
        #expect(backlog.task(1)?.deletion == nil)
        #expect(backlog.task(1)?.status == .todo)
    }

    @Test("A new workspace in the deleted one's ws-N leaves the task in Todo")
    func newWorkspaceInSameFolder() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        let backlog = try await backlog(of: project, workingIn: workspace)
        _ = try await delete(workspace, in: disk.center.store(for: project))
        await disk.app.trash.purgeWaiting()
        let next = try await disk.newWorkspace(in: project)
        #expect(next.folderName == workspace.folderName)
        #expect(backlog.task(1)?.status == .todo)
        #expect(backlog.task(1)?.link == nil)
    }

    // MARK: - Workspaces of several repositories

    /// A folder of several repositories with a workspace of some of them.
    private struct Group {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let model: WorkspaceModel
    }

    /// `ivroshe` without git holding `api`, `web` and `docs`, opened, with a workspace of `api` and `web`.
    private func group() async throws -> Group {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"])
        let root = await disk.open(disk.repo("ivroshe"))
        await root.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "count",
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
            )
        )
        #expect(root.workspaceError == nil)
        for member in root.members { await member.refreshGit() }
        let model = try #require(root.workspaces.first { $0.groupID != nil })
        return Group(disk: disk, root: root, model: model)
    }

    @Test("A workspace of several repositories is done only once every project with commits is merged")
    func groupDoneWhenWhole() async throws {
        let fixture = try await group()
        let disk = fixture.disk
        let root = fixture.root
        let model = fixture.model
        let backlog = try await backlog(of: root, workingIn: model, projects: ["api", "web"])
        let group = try #require(root.workspaceGroup(of: model))
        let api = try #require(group.member(of: disk.repo("ivroshe/api"))?.worktree)
        let web = try #require(group.member(of: disk.repo("ivroshe/web"))?.worktree)
        try disk.write("a.txt", "a\n", in: api)
        let apiTip = try await disk.commitAll("Add a", in: api)
        try disk.write("w.txt", "w\n", in: web)
        let webTip = try await disk.commitAll("Add w", in: web)
        for member in root.members { await member.refreshGit() }

        let rows = root.groupMembers(of: model)
        try #require(rows.first { $0.place.name == "api" }).worktree.markMerged(tip: apiTip)
        root.syncGroupModels()
        #expect(backlog.task(1)?.status == .inProgress)

        try #require(rows.first { $0.place.name == "web" }).worktree.markMerged(tip: webTip)
        root.syncGroupModels()
        #expect(backlog.task(1)?.status == .done)
    }

    @Test("Merge in Review of a workspace of several repositories makes its task done")
    func groupMergedInReview() async throws {
        let fixture = try await group()
        let disk = fixture.disk
        let root = fixture.root
        let model = fixture.model
        let backlog = try await backlog(of: root, workingIn: model)
        let api = try #require(root.workspaceGroup(of: model)?.member(of: disk.repo("ivroshe/api"))?.worktree)
        try disk.write("a.txt", "a\n", in: api)
        try await disk.commitAll("Add a", in: api)
        for member in root.members { await member.refreshGit() }
        let review = disk.center.store(for: root)
        await review.beginGroupMerge(model)
        await review.runGroupMerge(deleteAfter: false)
        #expect(backlog.task(1)?.status == .done)
        #expect(backlog.task(1)?.commit != nil)
    }

    @Test("Delete of a workspace of several repositories sends its task to Todo, Undo back in progress")
    func groupDeleteAndUndo() async throws {
        let fixture = try await group()
        let disk = fixture.disk
        let root = fixture.root
        let model = fixture.model
        let path = PathKey.normalized(model.path)
        let backlog = try await backlog(of: root, workingIn: model)
        let review = disk.center.store(for: root)
        let facts = try #require(try await review.groupDeleteFacts(of: model))
        await review.runGroupDelete(facts, choice: facts.defaultChoice)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a Delete notice with Undo, got \(String(describing: review.notice))")
            return
        }
        #expect(backlog.task(1)?.status == .todo)
        #expect(backlog.task(1)?.deletion?.batch == undo.batch)
        await review.undoDelete(undo)
        #expect(backlog.task(1)?.status == .inProgress)
        #expect(backlog.task(1)?.link?.workspace?.path == path)
    }

    @Test("A project added to the task's workspace from the sidebar joins the task's chips")
    func addedProjectJoinsChips() async throws {
        let fixture = try await group()
        let disk = fixture.disk
        let root = fixture.root
        let model = fixture.model
        let backlog = try await backlog(of: root, workingIn: model, projects: ["api", "web"])
        guard case .success = await root.addProject(disk.repo("ivroshe/docs"), to: model) else {
            Issue.record("expected docs to be added")
            return
        }
        #expect(backlog.task(1)?.projects == ["api", "web", "docs"])
    }

    @Test("Start agent in a folder of several repositories takes the task's projects; without any it waits for them")
    func groupStart() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let root = await disk.open(disk.repo("ivroshe"))
        let backlog = try #require(root.rootBacklog)
        await backlog.load()
        try backlog.add(title: "Show the Todo count on the project tab", label: .feature)
        #expect(root.backlogStartRefusal(of: try #require(backlog.task(1))) == .pickProjects)
        try backlog.setProjects(["web"], of: 1)
        await root.startAgent(onBacklogTask: 1)
        #expect(root.workspaceError == nil)
        let model = try #require(root.workspaces.first { $0.groupID != nil })
        #expect(model.branch == "feature/show-todo-count")
        #expect(root.workspaceGroup(of: model)?.members.map(\.project.lastPathComponent) == ["web"])
        #expect(backlog.task(1)?.link == root.backlogLink(of: model))
        #expect(backlog.task(1)?.status == .inProgress)
    }
}
