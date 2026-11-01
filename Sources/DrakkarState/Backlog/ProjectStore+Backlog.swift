import DrakkarCore
import Foundation

/// Why Start agent cannot start on a backlog task now.
package enum BacklogStartRefusal: Sendable, Hashable {
    /// The folder holds no repository: Start agent is not offered, the backlog still works.
    case noRepository
    /// A folder of several repositories whose task names no project to take.
    case pickProjects
    /// A workspace is being made for the task.
    case starting
    /// The task is in progress already.
    case inProgress
}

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

    /// Hands an event of a workspace or a Delete to the backlog of this project's root.
    func recordInBacklog(_ event: BacklogEvent) {
        rootBacklog?.record(event)
    }

    // MARK: - Start agent

    /// Why Start agent cannot start on `task` now, `nil` when it can.
    package func backlogStartRefusal(of task: BacklogTask) -> BacklogStartRefusal? {
        guard repository.hasRepositories else { return .noRepository }
        if isStartingBacklogTask(task.number) { return .starting }
        if task.status == .inProgress { return .inProgress }
        if repository.isMultiRepo, backlogProjects(of: task).isEmpty { return .pickProjects }
        return nil
    }

    /// True while Start agent makes a workspace for task `number`, also while "Set up workspaces for …?" asks
    /// before it: no one else takes the task meanwhile.
    package func isStartingBacklogTask(_ number: Int) -> Bool {
        if rootBacklog?.starting.contains(number) == true { return true }
        guard case .setUpWorkspaces(let question)? = (owner ?? self).dialog else { return false }
        return question.request.backlogTask == number
    }

    /// Starts the default agent on a backlog task in a new workspace from main (Start agent).
    ///
    /// The workspace is named after the task's title (``BacklogNaming``), `-2`, `-3` when the name is taken
    /// in any project it goes to; the branch type comes from the label. The agent gets the title and the
    /// description as its first prompt in a tab that opens in the background. The task goes in progress once
    /// the workspace is made, also when "Set up workspaces?" asks first; a creation that fails leaves it in
    /// Todo and shows why, as New workspace does. While the workspace is made or the question asks, the task
    /// is starting (``isStartingBacklogTask(_:)``): a second Start does nothing and agents cannot take it. A
    /// workspace made for the task links it only when no other listed workspace holds it by then.
    ///
    /// - Parameter number: The task's number.
    package func startAgent(onBacklogTask number: Int) async {
        guard let backlog = rootBacklog else { return }
        await backlog.load()
        guard let task = backlog.task(number), backlogStartRefusal(of: task) == nil, backlog.beginStart(of: number)
        else { return }
        defer { backlog.endStart(of: number) }
        let type = BacklogNaming.branchType(
            for: task.label,
            offered: app?.settings.branchTypes ?? BranchName.defaultTypes
        )
        let projects = backlogProjects(of: task)
        let roots =
            repository.isMultiRepo
            ? chosenProjects(of: NewWorkspaceRequest(projects: projects)).map(\.project.path) : [project.root]
        var taken: [URL: Set<String>] = [:]
        for root in roots { taken[root] = await takenBranches(in: root) }
        let name = BacklogNaming.name(fromTitle: task.title)
        for attempt in 1...Self.backlogNameAttempts {
            let candidate = BacklogNaming.name(name, attempt: attempt)
            let branch = BranchName.compose(type: type, name: candidate)
            if nameConflict(candidate, branch: branch, in: roots, chosen: [], takenBranches: taken) != nil { continue }
            let request = NewWorkspaceRequest(
                branchType: type,
                branchName: candidate,
                agent: .defaultAgent,
                projects: projects,
                task: Self.backlogPrompt(of: task),
                createdBy: .user,
                startsWithTask: true,
                backlogTask: number
            )
            // A branch made meanwhile, in any project, sends the start on to the next name.
            guard case .failure(let failure)? = await makeWorkspace(request, quietWhenTaken: true),
                failure.isTakenBranch
            else { return }
        }
        notice = .failure(title: "Workspace not created", detail: "Every name for \(name) is taken.")
    }

    /// How many names Start agent tries, `name` to `name-N`.
    private static let backlogNameAttempts = 50

    /// The first prompt of the agent Start agent starts: the title, then the description.
    static func backlogPrompt(of task: BacklogTask) -> String {
        let body = task.body.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? task.title : "\(task.title)\n\n\(body)"
    }

    /// The projects of this folder of several repositories a task's chips name, in the folder's order.
    private func backlogProjects(of task: BacklogTask) -> [GroupProject] {
        repository.projects.filter { !$0.isRoot && task.projects.contains($0.name) }.map {
            GroupProject(projectRoot: $0.path)
        }
    }

    /// Puts the backlog task a new workspace was made for in progress there.
    func linkBacklogTask(of request: NewWorkspaceRequest, to workspace: WorkspaceModel) {
        guard let number = request.backlogTask else { return }
        recordInBacklog(.taken(task: number, link: backlogLink(of: workspace)))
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
        if let pane = tabs.lazy.compactMap({ $0.panes[paneID] }).first { return pane }
        guard let sessionID else { return nil }
        return tabs.lazy.flatMap(\.panes.values).first { $0.sessionID == sessionID }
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
            recordInBacklog(.mergedIntoParent(workspace: path, parent: backlogWorkspace(parent)))
        } else {
            recordInBacklog(.merged(workspace: path, commit: commit, at: rootBacklog?.now() ?? Date()))
        }
    }

    /// Puts the done tasks of `workspace` back in progress once its merge is no longer seen.
    func noteMergeUndoneInBacklog(_ workspace: WorkspaceModel) {
        recordInBacklog(.mergeUndone(workspace: PathKey.normalized(workspace.path)))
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
