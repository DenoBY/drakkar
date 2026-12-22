import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The tasks of workspaces that are merged, deleted and brought back, on real repositories.
@MainActor
@Suite("Backlog tasks of workspaces end to end", .serialized, .hangGuard)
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
        await review.finish.beginDelete(workspace)
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        choice.deleteBranch = .force
        await review.finish.runDelete(choice: choice)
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
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        let task = try #require(backlog.task(1))
        #expect(task.status == .done)
        #expect(task.commit == (try await disk.git("rev-parse", "main", in: disk.repo())))
        #expect(task.doneAt != nil)
    }

    @Test(
        "A refresh while Drakkar's own merge holds the workspace leaves its task to that merge, which knows its commit"
    )
    func refreshDuringOwnMerge() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let backlog = try await backlog(of: project, workingIn: workspace)
        try await commit("count.txt", in: workspace.path, project, disk)
        let branch = try #require(workspace.branch)
        // The merge has gone into git; its own Merge has not told the backlog yet.
        let key = PathKey.normalized(workspace.path)
        project.removals.finishingByUser.insert(key)
        _ = try await disk.git("merge", "--no-ff", "-m", "Merge \(branch)", branch, in: disk.repo())
        await project.refreshGit()
        #expect(backlog.task(1)?.status == .inProgress)
        #expect(!workspace.isMerged)

        // Once no merge of Drakkar's holds it, a merge it did not make is noted.
        project.removals.finishingByUser.remove(key)
        await project.refreshGit()
        #expect(backlog.task(1)?.status == .done)
    }

    @Test("An agent's merge_workspace into main makes the task done too")
    func mergedByAgent() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let backlog = try await backlog(of: project, workingIn: workspace)
        try await commit("count.txt", in: workspace.path, project, disk)
        let result = try await project.mergeByAgent(workspace)
        #expect(!result.isError, "\(result.text)")
        #expect(backlog.task(1)?.status == .done)
        #expect(backlog.task(1)?.commit == (try await disk.git("rev-parse", "main", in: disk.repo())))
    }

    @Test("Merge of a child into its parent workspace moves the task to the parent; it stays in progress")
    func mergedIntoParent() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "parent")
        await project.creations.newWorkspace(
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
        await review.finish.beginMerge(child)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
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

        await review.finish.undoDelete(undo)
        task = try #require(backlog.task(1))
        #expect(task.status == .inProgress)
        #expect(task.link?.workspace?.path == path)
        #expect(backlog.isHeld(task))

        let again = try await delete(try #require(project.workspaces.first), in: review)
        #expect(backlog.task(1)?.deletion?.batch == again.batch)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(backlog.task(1)?.deletion == nil)
        #expect(backlog.task(1)?.status == .todo)
    }

    @Test("A new workspace after the deleted one takes the next ws-N and leaves the task in Todo")
    func newWorkspaceAfterDeleted() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        let backlog = try await backlog(of: project, workingIn: workspace)
        _ = try await delete(workspace, in: disk.center.store(for: project))
        await disk.app.workspaceTrash.trash.purgeWaiting()
        let next = try await disk.newWorkspace(in: project)
        #expect(next.folderName != workspace.folderName)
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
        await root.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "count",
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
            )
        )
        #expect(root.creations.error == nil)
        for member in root.members { await member.refreshGit() }
        let model = try #require(root.workspaces.first { $0.record.groupID != nil })
        return Group(disk: disk, root: root, model: model)
    }

    @Test("A workspace of several repositories is done only once every project with commits is merged")
    func groupDoneWhenWhole() async throws {
        let fixture = try await group()
        let disk = fixture.disk
        let root = fixture.root
        let model = fixture.model
        let backlog = try await backlog(of: root, workingIn: model, projects: ["api", "web"])
        let group = try #require(root.groups.workspaceGroup(of: model))
        let api = try #require(group.member(of: disk.repo("ivroshe/api"))?.worktree)
        let web = try #require(group.member(of: disk.repo("ivroshe/web"))?.worktree)
        try disk.write("a.txt", "a\n", in: api)
        let apiTip = try await disk.commitAll("Add a", in: api)
        try disk.write("w.txt", "w\n", in: web)
        let webTip = try await disk.commitAll("Add w", in: web)
        for member in root.members { await member.refreshGit() }

        let rows = root.groupMembers(of: model)
        try #require(rows.first { $0.place.name == "api" }).worktree.markMerged(tip: apiTip)
        await root.groups.syncGroupModels()
        #expect(backlog.task(1)?.status == .inProgress)

        try #require(rows.first { $0.place.name == "web" }).worktree.markMerged(tip: webTip)
        await root.groups.syncGroupModels()
        #expect(backlog.task(1)?.status == .done)
    }

    @Test("Merge in Review of a workspace of several repositories makes its task done")
    func groupMergedInReview() async throws {
        let fixture = try await group()
        let disk = fixture.disk
        let root = fixture.root
        let model = fixture.model
        let backlog = try await backlog(of: root, workingIn: model)
        let api = try #require(root.groups.workspaceGroup(of: model)?.member(of: disk.repo("ivroshe/api"))?.worktree)
        try disk.write("a.txt", "a\n", in: api)
        try await disk.commitAll("Add a", in: api)
        for member in root.members { await member.refreshGit() }
        let review = disk.center.store(for: root)
        await review.groupFinish.beginGroupMerge(model)
        await review.groupFinish.runGroupMerge(deleteAfter: false)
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
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: model))
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a Delete notice with Undo, got \(String(describing: review.notice))")
            return
        }
        #expect(backlog.task(1)?.status == .todo)
        #expect(backlog.task(1)?.deletion?.batch == undo.batch)
        await review.finish.undoDelete(undo)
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
        guard case .success = await root.groups.addProject(disk.repo("ivroshe/docs"), to: model) else {
            Issue.record("expected docs to be added")
            return
        }
        #expect(backlog.task(1)?.projects == ["api", "web", "docs"])
    }

    @Test("A workspace of a folder of several repositories made for a task takes it, with the link of that workspace")
    func groupTakesTask() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let root = await disk.open(disk.repo("ivroshe"))
        let backlog = try #require(root.rootBacklog)
        await backlog.load()
        try backlog.add(title: "Show the Todo count on the project tab", label: .feature)
        await root.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "count",
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) },
                backlogTask: 1
            )
        )
        #expect(root.creations.error == nil)
        let model = try #require(root.workspaces.first { $0.record.groupID != nil })
        #expect(backlog.task(1)?.status == .inProgress)
        #expect(backlog.task(1)?.link == root.backlogLink(of: model))
    }

    // MARK: - The Inbox point of a workspace

    /// Writes a report whose only point an agent took in `folder`, or nobody took for `nil`, and reads it.
    private func report(takenIn folder: URL?, root: URL, disk: DiskWorkspaces) async throws -> UUID {
        let taken = folder.map { folder in
            InboxPlanPoint.Taken(
                project: root.lastPathComponent,
                workspace: "count",
                workspacePath: folder.path(percentEncoded: false),
                projectPath: root.path(percentEncoded: false)
            )
        }
        let item = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Morning logs",
            projectPath: root.path(percentEncoded: false),
            createdAt: Date(),
            title: "Result",
            kind: .report(plan: [InboxPlanPoint(title: "Show the Todo count", taken: taken)], startedTasks: [])
        )
        let support = AppSupportFolder(url: disk.base.appending(path: "support", directoryHint: .isDirectory))
        try InboxFolder(folder: support.url).write(item)
        await disk.app.inbox.reload()
        return item.id
    }

    private func point(_ id: UUID, _ disk: DiskWorkspaces) throws -> InboxPlanPoint {
        try #require(disk.app.inbox.item(id)?.planPoints.first)
    }

    @Test("Delete frees the Inbox point of its workspace, Undo brings it back, and the app's minute leaves it")
    func inboxPointFollowsDeleteAndUndo() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        project.tabState.addTab(in: workspace.path, kind: .claude, start: .new(sessionID: UUID()), activating: false)
        let id = try await report(takenIn: workspace.path, root: disk.repo(), disk: disk)
        let review = disk.center.store(for: project)

        let undo = try await delete(workspace, in: review)
        #expect(try point(id, disk).taken == nil)
        #expect(try point(id, disk).released?.batch == undo.batch)
        // Undo still possible: the minute forgets nothing.
        await disk.app.inbox.tick()
        #expect(try point(id, disk).released?.batch == undo.batch)

        await review.finish.undoDelete(undo)
        #expect(try point(id, disk).taken?.workspacePath == workspace.path.path(percentEncoded: false))
        #expect(try point(id, disk).taken?.status == .needsYou)
        #expect(try point(id, disk).released == nil)
        await disk.app.inbox.tick()
        #expect(try point(id, disk).taken?.status == .needsYou)
    }

    @Test("Start agent in a folder of several repositories: Delete frees the point, Undo brings it back")
    func inboxPointOfGroupFollowsDeleteAndUndo() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"], hasInbox: true)
        let root = await disk.open(disk.repo("ivroshe"))
        for member in root.members { await member.refreshGit() }
        let id = try await report(takenIn: nil, root: disk.repo("ivroshe"), disk: disk)
        // Through the button: the path the point keeps must be the one Delete tells.
        try await disk.app.inbox.startAgent(id, point: 0, in: .newWorkspace)
        let taken = try #require(try point(id, disk).taken)
        for member in root.members { await member.refreshGit() }
        let model = try #require(root.workspaces.first { $0.record.groupID != nil })
        #expect(PathKey.normalized(URL(filePath: try #require(taken.workspacePath))) == PathKey.normalized(model.path))

        let review = disk.center.store(for: root)
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: model))
        var choice = facts.defaultChoice
        choice.confirmedLosingWork = true
        await review.groupFinish.runGroupDelete(facts, choice: choice)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a Delete notice with Undo, got \(String(describing: review.notice))")
            return
        }
        #expect(try point(id, disk).taken == nil)
        #expect(try point(id, disk).released?.batch == undo.batch)

        await review.finish.undoDelete(undo)
        #expect(try point(id, disk).taken?.workspacePath == taken.workspacePath)
        #expect(try point(id, disk).taken?.status == .needsYou)
    }

    @Test("A point taken again before Undo keeps its new owner, and that Undo brings back nothing later")
    func inboxPointTakenAgainBeforeUndo() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let id = try await report(takenIn: workspace.path, root: disk.repo(), disk: disk)
        let review = disk.center.store(for: project)
        let undo = try await delete(workspace, in: review)

        try await disk.app.inbox.addToBacklog(id, point: 0)
        let again = try #require(try point(id, disk).taken)
        #expect(again.backlogTask != nil)
        #expect(try point(id, disk).released == nil)

        await review.finish.undoDelete(undo)
        #expect(try point(id, disk).taken == again)

        try await disk.app.inbox.undoAddToBacklog(id, point: 0)
        #expect(try point(id, disk).taken == nil)
        #expect(try point(id, disk).released == nil)
    }

    @Test("Once the trash is purged the release is forgotten")
    func inboxReleaseForgottenAtPurge() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let id = try await report(takenIn: workspace.path, root: disk.repo(), disk: disk)
        _ = try await delete(workspace, in: disk.center.store(for: project))
        #expect(try point(id, disk).released != nil)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try point(id, disk).taken == nil)
        #expect(try point(id, disk).released == nil)
    }

    @Test("A release whose Undo ended without a word is forgotten at the next minute")
    func inboxReleaseOfEarlierRunForgotten() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let id = try await report(takenIn: workspace.path, root: disk.repo(), disk: disk)
        _ = try await delete(workspace, in: disk.center.store(for: project))
        let batch = try #require(try point(id, disk).released?.batch)
        disk.app.workspaceTrash.trash.finishUndo(batch)
        await disk.app.inbox.tick()
        #expect(try point(id, disk).released == nil)
    }

    @Test("A card stuck from before: its workspace long gone, the point recovers at the app's minute, in the file too")
    func inboxStuckCardRecovers() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        await disk.app.inbox.reload()
        _ = try await delete(workspace, in: disk.center.store(for: project))
        await disk.app.workspaceTrash.trash.purgeWaiting()

        let id = try await report(takenIn: workspace.path, root: disk.repo(), disk: disk)
        #expect(try point(id, disk).taken != nil)
        await disk.app.inbox.tick()
        #expect(try point(id, disk).taken == nil)
        #expect(try point(id, disk).released == nil)
        await disk.app.inbox.writesEnded()
        await disk.app.inbox.reload()
        #expect(try point(id, disk).taken == nil)
    }

    @Test("Of a project that is not open: a workspace still there stays, a gone one frees its point")
    func inboxPointOfClosedProject() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let root = disk.repo()
        let there = disk.base.appending(path: "worktrees/there", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
        let gone = disk.base.appending(path: "worktrees/gone", directoryHint: .isDirectory)
        let stays = try await report(takenIn: there, root: root, disk: disk)
        let frees = try await report(takenIn: gone, root: root, disk: disk)
        #expect(disk.app.appWindows.project(at: root) == nil)

        await disk.app.inbox.tick()
        #expect(try point(stays, disk).taken != nil)
        #expect(try point(frees, disk).taken == nil)
    }

    @Test("A project whose own folder is away, as on a drive not mounted, keeps its points")
    func inboxPointOfMissingProject() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let away = disk.base.appending(path: "volume/project", directoryHint: .isDirectory)
        let id = try await report(takenIn: away.appending(path: "ws-1"), root: away, disk: disk)
        await disk.app.inbox.tick()
        #expect(try point(id, disk).taken != nil)
    }

    @Test("A folder of workspaces that is away, as on a drive not mounted, keeps the points of a project not open")
    func inboxPointOfMissingLocation() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let away = disk.base.appending(path: "volume/worktrees/repo/ws-1", directoryHint: .isDirectory)
        let id = try await report(takenIn: away, root: disk.repo(), disk: disk)
        await disk.app.inbox.tick()
        #expect(try point(id, disk).taken != nil)
    }

    @Test("A point looking stuck stays while its Delete runs or can be undone, and frees once it can't")
    func inboxPointWhileDeleteIsUndoable() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let key = PathKey.normalized(workspace.path)
        await disk.app.inbox.reload()
        _ = try await delete(workspace, in: disk.center.store(for: project))

        let id = try await report(takenIn: workspace.path, root: disk.repo(), disk: disk)
        await disk.app.inbox.tick()
        #expect(try point(id, disk).taken != nil)

        await disk.app.workspaceTrash.trash.purgeWaiting()
        project.removals.finishingByUser.insert(key)
        await disk.app.inbox.tick()
        #expect(try point(id, disk).taken != nil)

        project.removals.finishingByUser.remove(key)
        await disk.app.inbox.tick()
        #expect(try point(id, disk).taken == nil)
    }

    @Test("A row whose folder went missing keeps the point until the user forgets it")
    func inboxPointOfMissingRow() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let id = try await report(takenIn: workspace.path, root: disk.repo(), disk: disk)
        try FileManager.default.removeItem(at: workspace.path)
        await project.refreshGit()
        let row = try #require(project.workspaces.first { $0.path == workspace.path })
        #expect(row.availability == .missing)

        await disk.app.inbox.tick()
        #expect(try point(id, disk).taken != nil)

        await project.worktrees.forgetMissing(row)
        #expect(try point(id, disk).taken == nil)
        #expect(try point(id, disk).released == nil)
    }

    @Test("Merged and deleted: the point is not offered again, at the Delete or later")
    func inboxPointOfMergedWorkspace() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let id = try await report(takenIn: workspace.path, root: disk.repo(), disk: disk)
        try await commit("count.txt", in: workspace.path, project, disk)
        let review = disk.center.store(for: project)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(!FileManager.default.fileExists(atPath: workspace.path.path(percentEncoded: false)))

        #expect(try point(id, disk).taken?.isMerged == true)
        #expect(try point(id, disk).released == nil)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        await disk.app.inbox.tick()
        #expect(try point(id, disk).taken?.workspace == "count")
    }

    @Test("A merge the Inbox was not told of counts too, as one of a run before this: Delete frees nothing")
    func inboxPointOfWorkspaceMergedEarlier() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let id = try await report(takenIn: workspace.path, root: disk.repo(), disk: disk)
        // At the branch's own head: a count that ends after it forgets a merge at any other tip.
        workspace.markMerged(tip: try await disk.git("rev-parse", "HEAD", in: workspace.path))
        await project.worktrees.refreshCounts()
        _ = try await delete(workspace, in: disk.center.store(for: project))
        #expect(try point(id, disk).taken?.isMerged == true)
        #expect(try point(id, disk).released == nil)
    }

    @Test("A workspace of several repositories merged as a whole keeps its point through its Delete")
    func inboxPointOfMergedGroup() async throws {
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"],
            hasInbox: true
        )
        let root = await disk.open(disk.repo("ivroshe"))
        await root.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "count",
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
            )
        )
        for member in root.members { await member.refreshGit() }
        let model = try #require(root.workspaces.first { $0.record.groupID != nil })
        let id = try await report(takenIn: model.path, root: disk.repo("ivroshe"), disk: disk)
        let api = try #require(root.groups.workspaceGroup(of: model)?.member(of: disk.repo("ivroshe/api"))?.worktree)
        try disk.write("count.txt", "count\n", in: api)
        try await disk.commitAll("Add count", in: api)
        for member in root.members { await member.refreshGit() }
        let review = disk.center.store(for: root)
        await review.groupFinish.beginGroupMerge(model)
        await review.groupFinish.runGroupMerge(deleteAfter: true)
        #expect(!FileManager.default.fileExists(atPath: model.path.path(percentEncoded: false)))
        #expect(try point(id, disk).taken?.isMerged == true)
        #expect(try point(id, disk).released == nil)
    }
}
