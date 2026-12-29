import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The engine notes in a project's backlog the workspaces it merges and deletes, so a machine whose Merge or Delete runs
// with no client keeps its backlog as the window would. A client that shows the Merge or Delete notes the same in its
// copy, which then changes nothing.
extension BacklogTools {
    /// The kind of the `backlog` event of a note of what happened to a workspace.
    static let workspaceNoteKind = "workspace"

    /// Notes in the backlog of the project of `ended` that the Delete took its workspace.
    ///
    /// The tasks worked on there go back to Todo, with the Delete's batch while its Undo is offered. A Delete that kept
    /// the workspace, stopped before it went, or left the folder of a workspace of several repositories notes nothing,
    /// as the window's.
    func note(_ ended: DeleteEnded, trash: EngineTrash, in background: TaskBag) {
        guard case .removed(let result, let batch) = ended.outcome else { return }
        // A workspace of several repositories went only with its folder, which stays when a part did not go.
        if let group = ended.group {
            guard !group.folderStays else { return }
        } else {
            guard !result.failedToRemove else { return }
        }
        let project = PathKey.normalized(ended.project)
        let workspace = PathKey.normalized(ended.workspace)
        background.run {
            let undo = await trash.keeps(batch) ? batch : nil
            await record(.deleted(workspace: workspace, batch: undo), inBacklogOf: project)
        }
    }

    nonisolated(nonsending) func noteUndone(_ batch: UUID, project: URL) async {
        await record(.deletionUndone(batch: batch), inBacklogOf: PathKey.normalized(project))
    }

    /// Notes in the backlog of the project of `request` that its workspace's branch went into `target` at `commit`:
    /// into a parent workspace its tasks go on there, into the main checkout they are done.
    nonisolated(nonsending) func noteMerged(_ request: MergeRequest, into target: MergeTarget, commit: String?) async {
        await noteMerged(project: request.project, workspace: request.workspace, into: target, commit: commit)
    }

    /// Notes in the backlog of `project` that the branch of its workspace at `workspace` went into `target` at
    /// `commit`, as a Merge or an agent's own merge of its child did: into a parent workspace its tasks go on there, into
    /// the main checkout they are done.
    nonisolated(nonsending) func noteMerged(project: URL, workspace: URL, into target: MergeTarget, commit: String?)
        async
    {
        let project = PathKey.normalized(project)
        let workspace = PathKey.normalized(workspace)
        let event: BacklogEvent =
            target.isParent
            ? .mergedIntoParent(
                workspace: workspace,
                parent: BacklogWorkspace(path: PathKey.normalized(target.folder), branch: target.branch)
            ) : .merged(workspace: workspace, commit: commit, at: Date())
        await record(event, inBacklogOf: project)
    }

    /// Notes in the backlog of the folder of several repositories `group` is of that every project of it went in, the
    /// first at `commit`: into a parent workspace its tasks go on there, into the main checkouts they are done.
    nonisolated(nonsending) func noteMerged(_ group: WorkspaceGroup, commit: String?) async {
        let project = PathKey.normalized(group.root)
        let workspace = PathKey.normalized(group.folder)
        let event: BacklogEvent
        if let parent = group.parent {
            let key = PathKey.normalized(parent)
            let branch = await groups.load().first { PathKey.normalized($0.folder) == key }?.branch
            event = .mergedIntoParent(workspace: workspace, parent: BacklogWorkspace(path: key, branch: branch))
        } else {
            event = .merged(workspace: workspace, commit: commit, at: Date())
        }
        await record(event, inBacklogOf: project)
    }

    /// Applies `event`, one that does not ask which workspaces the project lists, as a Delete's, to the backlog kept for
    /// the normalized root `project` and tells the clients; a backlog the event does not change, a project's that has
    /// none among them, is not written.
    private nonisolated(nonsending) func record(_ event: BacklogEvent, inBacklogOf project: String) async {
        await record(event, inBacklogOf: project) { _ in false }
    }

    /// Applies `event` to the backlog kept for the normalized root `project` and tells the clients, `listed` telling
    /// which workspaces the project lists; a backlog the event does not change is not written.
    nonisolated(nonsending) func record(
        _ event: BacklogEvent,
        inBacklogOf project: String,
        listed: @escaping @Sendable (String) -> Bool
    ) async {
        var backlog = await files.content(of: project).replica.backlog
        guard backlog.apply(event, listed: listed) else { return }
        let apply: @Sendable (inout Backlog, (String) -> Bool) -> Void = { backlog, listed in
            _ = backlog.apply(event, listed: listed)
        }
        _ = await changeBacklog(
            of: project,
            origin: nil,
            kind: Self.workspaceNoteKind,
            listed: listed,
            apply
        )
    }
}
