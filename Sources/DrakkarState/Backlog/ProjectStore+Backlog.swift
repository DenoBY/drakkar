import DrakkarModel
import Foundation

extension ProjectStore {
    /// The backlog of this project's root; a member of a folder of several repositories has the folder's.
    package var rootBacklog: BacklogStore? {
        let root = owner ?? self
        return root.app?.backlog(for: root)
    }

    /// The projects of this folder of several repositories a task can name, in the folder's order; empty for
    /// any other folder.
    package var backlogProjectNames: [String] {
        repository.isMultiRepo ? repository.projects.filter { !$0.isRoot }.map(\.name) : []
    }

    /// Keeps the width the user dragged the Backlog's task card to, with the project for the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeBacklogCard(to width: Double?) {
        guard backlogCardWidth != width else { return }
        backlogCardWidth = width
        app?.scheduleSave()
    }

    /// Shows the Backlog with task `number` selected, its card beside the list.
    package func showBacklogTask(_ number: Int) {
        show(.backlog)
        backlogTaskToShow = number
    }

    /// Forgets the task ``showBacklogTask(_:)`` asked for, once the Backlog selected it.
    package func backlogTaskShown() {
        backlogTaskToShow = nil
    }

    /// Hands an event of a workspace or a Delete to the backlog of this project's root and to the Inbox.
    func recordWorkspaceEvent(_ event: BacklogEvent) {
        rootBacklog?.record(event)
        (owner ?? self).app?.inbox.record(event)
    }

    /// Tells the backlog and the Inbox the workspace at the normalized `path` was deleted.
    ///
    /// - Parameters:
    ///   - path: The workspace's folder, normalized.
    ///   - batch: The trash batch of a Delete that can be undone; `nil` for one that can't.
    ///   - wasMerged: The workspace was merged before: a point it works on is done, whenever that merge was told.
    func noteWorkspaceDeleted(at path: String, batch: UUID?, wasMerged: Bool) {
        if wasMerged {
            (owner ?? self).app?.inbox.record(.merged(workspace: path, commit: nil, at: Date()))
        }
        recordWorkspaceEvent(.deleted(workspace: path, batch: batch))
    }

    /// Puts the backlog task a new workspace was made for in progress there.
    func linkBacklogTask(of request: NewWorkspaceRequest, to workspace: WorkspaceModel) {
        guard let number = request.backlogTask else { return }
        recordWorkspaceEvent(.taken(task: number, link: backlogLink(of: workspace)))
    }

    // MARK: - Links

    /// The link of a task worked on in `workspace`.
    package func backlogLink(of workspace: WorkspaceModel) -> BacklogLink {
        .workspace(BacklogWorkspace(path: PathKey.normalized(workspace.path), branch: workspace.branch))
    }

    /// The link of a task an agent works on in the main checkout, in `pane`.
    package func backlogLink(of pane: PaneModel) -> BacklogLink {
        .mainSession(paneID: pane.id, sessionID: pane.sessionID)
    }

    /// The listed workspace a task is worked on in; `nil` for none, or one the project does not list.
    package func backlogWorkspace(of task: BacklogTask) -> WorkspaceModel? {
        guard let path = task.link?.workspace?.path else { return nil }
        return workspaces.first { PathKey.normalized($0.path) == path }
    }

    /// The pane an agent works on a task in, in the main checkout; `nil` once it closed ("Session closed").
    ///
    /// A pane restored on launch comes back under a new id, so it is found by its session then.
    package func backlogPane(of task: BacklogTask) -> PaneModel? {
        guard case .mainSession(let paneID, let sessionID)? = task.link else { return nil }
        return pane(id: paneID, session: sessionID)
    }

    /// The pane `id`, else the one on `session`: a pane restored on launch comes back under a new id.
    func pane(id: UUID?, session: String?) -> PaneModel? {
        if let id, let pane = tabs.lazy.compactMap({ $0.panes[id] }).first { return pane }
        guard let session else { return nil }
        return tabs.lazy.flatMap(\.panes.values).first { $0.sessionID == session }
    }

    /// Shows the workspace a task is worked on in, in the Workspaces mode (Go to workspace): its last tab, or
    /// the mode with its row when it has none open.
    package func goToBacklogWorkspace(of task: BacklogTask) {
        guard let workspace = backlogWorkspace(of: task) else { return }
        if let tab = tab(for: workspace) {
            activate(tab)
        } else {
            show(.workspaces)
        }
    }

    /// Shows the tab and pane an agent works on a task in, in the main checkout (Go to session).
    package func goToBacklogSession(of task: BacklogTask) {
        guard let pane = backlogPane(of: task), let tab = tabs.first(where: { $0.panes[pane.id] === pane })
        else { return }
        tab.focusedPaneID = pane.id
        activate(tab)
    }

    // MARK: - Merge

    /// Moves the tasks of `workspace` once it is merged: into a parent workspace they go on there, into main
    /// (or a parent that is the main checkout) they are done with `commit`.
    ///
    /// - Parameters:
    ///   - workspace: The workspace merged.
    ///   - commit: The commit of the merge in its target, when it is known.
    ///   - wholeGroup: True when every project of a workspace of several repositories is merged; without it,
    ///     such a workspace counts as merged only when its projects' rows all say so.
    func noteMergedInBacklog(_ workspace: WorkspaceModel, commit: String?, wholeGroup: Bool = false) {
        if !wholeGroup, workspaceGroup(of: workspace) != nil, !isWholeGroupMerged(workspace) { return }
        let path = PathKey.normalized(workspace.path)
        if let parent = parentWorkspace(of: workspace), !parent.isMain,
            workspaceGroup(of: workspace) != nil || mergeTarget(of: workspace).isParent
        {
            recordWorkspaceEvent(.mergedIntoParent(workspace: path, parent: backlogWorkspace(parent)))
        } else {
            recordWorkspaceEvent(.merged(workspace: path, commit: commit, at: rootBacklog?.now() ?? Date()))
        }
    }

    /// Puts the done tasks of `workspace` back in progress once its merge is no longer seen.
    func noteMergeUndoneInBacklog(_ workspace: WorkspaceModel) {
        recordWorkspaceEvent(.mergeUndone(workspace: PathKey.normalized(workspace.path)))
    }

    private func backlogWorkspace(_ workspace: WorkspaceModel) -> BacklogWorkspace {
        BacklogWorkspace(path: PathKey.normalized(workspace.path), branch: workspace.branch)
    }

    /// True when every project of a workspace of several repositories is merged or has nothing to merge, and
    /// at least one went in.
    private func isWholeGroupMerged(_ row: WorkspaceModel) -> Bool {
        let root = owner ?? self
        guard let group = root.workspaceGroup(of: row) else { return false }
        let rows = root.groupMembers(of: row).map(\.worktree)
        guard !rows.isEmpty, rows.count == group.members.count, rows.contains(where: \.isMerged) else { return false }
        return rows.allSatisfy { $0.isMerged || $0.commitsAhead == 0 }
    }
}

extension AppStore {
    /// Brings the tasks of the Delete of `batch` back in progress, once its Undo restored the workspaces.
    func noteDeletionUndoneInBacklogs(_ batch: UUID) {
        for backlog in backlogs.values { backlog.record(.deletionUndone(batch: batch)) }
    }

    /// Forgets the Delete of `batch` in the tasks it sent back to Todo, once it can no longer be undone.
    func noteBatchPurgedInBacklogs(_ batch: UUID) {
        for backlog in backlogs.values { backlog.record(.batchPurged(batch)) }
    }
}
