import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The name the user gave a workspace in the sidebar: Undo of its Delete brings it back, a new workspace made after the
/// purge takes a folder of its own and not the name.
@Suite("Workspace names and the trash", .serialized)
@MainActor
struct WorkspaceNameReuseTests {
    private func plainRoot() async throws -> (disk: DiskWorkspaces, root: ProjectStore) {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let root = await disk.open(disk.repo("ivroshe"))
        return (disk, root)
    }

    private func groupRequest(_ disk: DiskWorkspaces, name: String) -> NewWorkspaceRequest {
        NewWorkspaceRequest(
            branchType: "feature",
            branchName: name,
            agent: .shell,
            projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
        )
    }

    private func groupModel(in root: ProjectStore) throws -> WorkspaceModel {
        try #require(root.workspaces.first { $0.record.groupID != nil })
    }

    private func savedName(of path: URL, in disk: DiskWorkspaces, root: URL) -> String? {
        disk.app.preferences.preferences(for: root).workspaceNames[PathKey.normalized(path)]
    }

    @discardableResult
    private func deleteGroup(_ model: WorkspaceModel, in root: ProjectStore, disk: DiskWorkspaces) async throws
        -> DeleteUndo?
    {
        let review = disk.center.store(for: root)
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: model))
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        guard case .deleted(_, _, _, _, let undo) = review.notice else {
            Issue.record("expected a Delete notice, got \(String(describing: review.notice))")
            return nil
        }
        return undo
    }

    @discardableResult
    private func delete(_ model: WorkspaceModel, in project: ProjectStore, disk: DiskWorkspaces) async throws
        -> DeleteUndo?
    {
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(model)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        guard case .deleted(_, _, _, _, let undo) = review.notice else {
            Issue.record("expected a Delete notice, got \(String(describing: review.notice))")
            return nil
        }
        return undo
    }

    @Test("A renamed workspace of several repositories comes back from Undo with its name")
    func groupUndoKeepsName() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(groupRequest(disk, name: "blocks"))
        let model = try groupModel(in: root)
        let folder = model.path
        root.tabState.rename(model, to: "blocks-constructor")
        let undo = try #require(try await deleteGroup(model, in: root, disk: disk))
        await root.refreshGit()
        await disk.center.store(for: root).finish.undoDelete(undo)
        #expect(try groupModel(in: root).name == "blocks-constructor")
        #expect(savedName(of: folder, in: disk, root: root.project.root) == "blocks-constructor")
    }

    @Test("A listing while its Delete runs keeps the name of a renamed workspace of several repositories")
    func listingDuringDeleteKeepsName() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(groupRequest(disk, name: "blocks"))
        let model = try groupModel(in: root)
        let folder = model.path
        root.tabState.rename(model, to: "blocks-constructor")
        let key = PathKey.normalized(folder)
        root.removals.removingWorktrees.insert(key)
        root.tabState.retireTabs(at: [key], batch: UUID())

        let recordForgottenBeforeTheAnswer: [WorkspaceGroup] = []
        root.listGroups(recordForgottenBeforeTheAnswer, present: [:])
        #expect(!root.workspaces.contains { $0 === model })
        #expect(savedName(of: folder, in: disk, root: root.project.root) == "blocks-constructor")
    }

    private struct UndoUnderWay {
        var disk: DiskWorkspaces
        var root: ProjectStore
        var answer: HeldAnswer
        var undo: Task<Void, Never>
    }

    private func undoUnderWay(
        repositories: [String],
        mover: @escaping WorktreeTrash.Mover = WorktreeTrash.rename
    ) async throws -> UndoUnderWay {
        let answer = HeldAnswer()
        let disk = try await DiskWorkspaces(
            repositories: repositories,
            mover: mover,
            transport: { answer.wrap($0) }
        )
        if repositories.contains("ivroshe") {
            try disk.write(".gitignore", "api/\nweb/\n", in: disk.repo("ivroshe"))
            try await disk.commitAll("Ignore the projects", in: disk.repo("ivroshe"))
        }
        let root = await disk.open(disk.repo("ivroshe"))
        await root.creations.newWorkspace(groupRequest(disk, name: "blocks"))
        await root.refreshGit()
        for member in root.members { await member.refreshGit() }
        let deleted = try #require(try await deleteGroup(try groupModel(in: root), in: root, disk: disk))
        #expect(root.workspaces.isEmpty)

        answer.arm("workspace.trash.restore")
        let undo = Task { await disk.center.store(for: root).finish.undoDelete(deleted) }
        #expect(await eventually { answer.isHolding })
        for member in root.members { await member.refreshGit() }
        await root.refreshGit()
        return UndoUnderWay(disk: disk, root: root, answer: answer, undo: undo)
    }

    @Test(
        "A workspace of several repositories has no row while Undo brings its folders back, and one whole at its end",
        arguments: [["ivroshe/api", "ivroshe/web"], ["ivroshe", "ivroshe/api", "ivroshe/web"]]
    )
    func groupRowWaitsForUndo(repositories: [String]) async throws {
        let running = try await undoUnderWay(repositories: repositories)
        let root = running.root
        #expect(root.workspaces.isEmpty)
        #expect(running.disk.app.workspaceGroups.all.isEmpty)

        running.answer.release()
        await running.undo.value
        let model = try groupModel(in: root)
        #expect(root.groups.workspaceGroup(of: model)?.members.count == repositories.count)
        #expect(root.groupMembers(of: model).count == repositories.count)
    }

    @Test("Undo that brings back a part of a workspace of several repositories leaves no record of it")
    func partialUndoLeavesNoRecord() async throws {
        let trashed = Mutex<Set<String>>([])
        let running = try await undoUnderWay(
            repositories: ["ivroshe/api", "ivroshe/web"],
            mover: { from, to in
                let isWebComingBack = to.lastPathComponent == "web" && trashed.withLock { $0.contains(to.path) }
                if isWebComingBack { throw CocoaError(.fileWriteNoPermission) }
                try WorktreeTrash.rename(from, to)
                trashed.withLock { _ = $0.insert(from.path) }
            }
        )
        let api = try #require(running.root.members.first { $0.project.name == "api" })
        let listedBeforeTheEnd = api.watch.startRefresh()

        running.answer.release()
        await running.undo.value
        #expect(api.watch.startRefresh().generation > listedBeforeTheEnd.generation)
        #expect(running.disk.app.workspaceGroups.all.isEmpty)
        #expect(running.root.workspaces.isEmpty)
    }

    @Test("A new workspace of several repositories after a purged one takes another folder, not its name")
    func groupNameNotInherited() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(groupRequest(disk, name: "blocks"))
        let old = try groupModel(in: root)
        let folder = old.path
        root.tabState.rename(old, to: "blocks-constructor")
        try await deleteGroup(old, in: root, disk: disk)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        await root.groups.syncGroupModels()
        #expect(savedName(of: folder, in: disk, root: root.project.root) == nil)

        await root.creations.newWorkspace(groupRequest(disk, name: "preview"))
        let new = try groupModel(in: root)
        #expect(PathKey.normalized(new.path) != PathKey.normalized(folder))
        #expect(new.name != "blocks-constructor")
        await root.refreshGit()
        await root.groups.syncGroupModels()
        #expect(try groupModel(in: root).name != "blocks-constructor")
    }

    @Test("A name left saved for a folder no workspace holds does not pass to a new workspace")
    func staleNameNotInherited() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(groupRequest(disk, name: "blocks"))
        let old = try groupModel(in: root)
        let folder = old.path
        try await deleteGroup(old, in: root, disk: disk)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        root.updatePreferences { $0.workspaceNames[PathKey.normalized(folder)] = "blocks-constructor" }

        await root.creations.newWorkspace(groupRequest(disk, name: "preview"))
        #expect(PathKey.normalized(try groupModel(in: root).path) != PathKey.normalized(folder))
        #expect(try groupModel(in: root).name != "blocks-constructor")
        await root.refreshGit()
        await root.groups.syncGroupModels()
        #expect(try groupModel(in: root).name != "blocks-constructor")
    }

    @Test("The purge forgets the name of a renamed workspace of several repositories before any listing")
    func purgeForgetsGroupName() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(groupRequest(disk, name: "blocks"))
        let model = try groupModel(in: root)
        let folder = model.path
        root.tabState.rename(model, to: "blocks-constructor")
        try await deleteGroup(model, in: root, disk: disk)
        await root.refreshGit()
        await root.groups.syncGroupModels()
        #expect(savedName(of: folder, in: disk, root: root.project.root) == "blocks-constructor")

        // A workspace whose folder takes the typed name again may come before the next listing.
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(savedName(of: folder, in: disk, root: root.project.root) == nil)
    }

    @Test("A renamed workspace of one repository comes back from Undo with its name")
    func undoKeepsName() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let model = try await disk.newWorkspace(in: project, type: "feature", name: "blocks")
        let path = model.path
        project.tabState.rename(model, to: "blocks-constructor")
        let undo = try #require(try await delete(model, in: project, disk: disk))
        await project.refreshGit()
        await disk.center.store(for: project).finish.undoDelete(undo)
        let back = try #require(project.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(path) })
        #expect(back.name == "blocks-constructor")
    }

    @Test("A new workspace of one repository after a purged one takes another folder, not its name")
    func nameNotInherited() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let old = try await disk.newWorkspace(in: project, type: "feature", name: "blocks")
        let path = old.path
        project.tabState.rename(old, to: "blocks-constructor")
        try await delete(old, in: project, disk: disk)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        project.updatePreferences { $0.workspaceNames[PathKey.normalized(path)] = "blocks-constructor" }

        let new = try await disk.newWorkspace(in: project, type: "feature", name: "blocks")
        #expect(PathKey.normalized(new.path) != PathKey.normalized(path))
        #expect(new.name != "blocks-constructor")
    }
}
