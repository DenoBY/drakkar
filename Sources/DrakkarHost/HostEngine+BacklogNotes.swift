import DrakkarModel
import DrakkarProtocol

// What a project's backlog notes of the workspaces the engine deletes, noted by the engine itself: a machine whose Delete
// runs with no client, as an agent's own at the end of its turn or a merged child's, keeps its backlog as the window
// would. A client that shows the Delete notes the same in its copy, which then changes nothing.
extension HostEngine {
    /// The kind of the `backlog` event of a note of what happened to a workspace.
    static let workspaceNoteKind = "workspace"

    /// Notes in the backlog of the project of `ended` that the Delete took its workspace.
    ///
    /// The tasks worked on there go back to Todo, with the Delete's batch while its Undo is offered. A Delete that kept
    /// the workspace, stopped before it went, or left the folder of a workspace of several repositories notes nothing,
    /// as the window's.
    func noteInBacklog(_ ended: DeleteEnded) {
        guard case .removed(let result, let batch) = ended.outcome else { return }
        // A workspace of several repositories went only with its folder, which stays when a part did not go.
        if let group = ended.group {
            guard !group.folderStays else { return }
        } else {
            guard !result.failedToRemove else { return }
        }
        let project = PathKey.normalized(ended.project)
        let workspace = PathKey.normalized(ended.workspace)
        let trash = deleter.trash
        Task {
            let undo = await trash.keeps(batch) ? batch : nil
            await record(.deleted(workspace: workspace, batch: undo), inBacklogOf: project)
        }
    }

    /// Applies `event`, one that does not ask which workspaces the project lists, as a Delete's, to the backlog kept for
    /// the normalized root `project` and tells the clients; a backlog the event does not change, a project's that has
    /// none among them, is not written.
    private func record(_ event: BacklogEvent, inBacklogOf project: String) async {
        var backlog = await backlogFiles.content(of: project).replica.backlog
        guard backlog.apply(event) else { return }
        let apply: @Sendable (inout Backlog, (String) -> Bool) -> Void = { backlog, listed in
            _ = backlog.apply(event, listed: listed)
        }
        _ = await changeBacklog(of: project, origin: nil, kind: Self.workspaceNoteKind, listed: { _ in false }, apply)
    }
}
