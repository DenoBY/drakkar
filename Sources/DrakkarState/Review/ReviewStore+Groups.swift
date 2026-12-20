import DrakkarModel
import Foundation

/// What Review shows of a workspace of several repositories: whether its Merge is offered, what its last Merge put
/// in or stopped on, and the merge or rebase stopped in one of its projects, which the review of that project's
/// repository resolves.
extension ReviewStore {
    /// True when `workspace` is a workspace of a folder of several repositories: it merges and pushes project
    /// by project.
    package func isGroup(_ workspace: WorkspaceModel) -> Bool {
        !workspace.isMain && project?.groups.workspaceGroup(of: workspace) != nil
    }

    // MARK: - Availability

    /// The first merge or rebase stopped in a project of the workspace `workspace` of several repositories,
    /// with the project's name; `nil` when none is.
    package func stoppedProject(of workspace: WorkspaceModel) -> (name: String, operation: GitOperation)? {
        guard let project else { return nil }
        for member in project.groupMembers(of: workspace) {
            if let stopped = member.worktree.stoppedOperation { return (member.place.name, stopped) }
        }
        return nil
    }

    /// Why Merge of the workspace `workspace` of several repositories is not offered, `nil` when it is: a
    /// merge or rebase stopped in any of its projects, naming it, then no project with commits.
    package func groupMergeBlock(of workspace: WorkspaceModel) -> FinishBlock? {
        if let stopped = stoppedProject(of: workspace) { return .stoppedIn(stopped.operation, project: stopped.name) }
        guard target === workspace, !projects.isEmpty else { return nil }
        let withCommits = projects.filter { !$0.facts.commits.isEmpty }
        if !withCommits.isEmpty { return squashedIn(withCommits, of: workspace) ? .merged : nil }
        if groupFinish.mergedGroups[Self.key(workspace)] != nil { return .merged }
        return projects.contains { !$0.facts.status.changes.isEmpty } ? .commitFirst : .noCommits
    }

    /// True when every project of `slices` was merged at the tip it is on now: a squash leaves the branch's
    /// own commits outside its target, which then still counts them.
    private func squashedIn(_ slices: [ReviewProjectSlice], of workspace: WorkspaceModel) -> Bool {
        guard let project else { return false }
        let members = project.groupMembers(of: workspace)
        return slices.allSatisfy { slice in
            guard let row = members.first(where: { $0.place == slice.project })?.worktree else { return false }
            return row.isMerged && row.mergedTip == slice.facts.status.head
        }
    }

    /// Why Push of the workspace `workspace` of several repositories is not offered, `nil` when it is: a merge
    /// or rebase stopped in any project, naming it, then no project with commits.
    package func groupPushBlock(of workspace: WorkspaceModel) -> FinishBlock? {
        if let stopped = stoppedProject(of: workspace) { return .stoppedIn(stopped.operation, project: stopped.name) }
        guard target === workspace, !projects.isEmpty else { return nil }
        if projects.contains(where: { !$0.facts.commits.isEmpty }) { return nil }
        return projects.contains { !$0.facts.status.changes.isEmpty } ? .commitFirst : .noCommits
    }

    /// The projects of the reviewed workspace of several repositories that have commits to merge, as its
    /// last read found them.
    package var projectsWithCommits: [ReviewProjectSlice] {
        projects.filter { !$0.facts.commits.isEmpty }
    }

    /// How many projects Merge of the reviewed workspace of several repositories names, as
    /// ``GroupFinishCount`` counts them.
    package var groupFinishCount: Int {
        GroupFinishCount.of(
            withCommits: projectsWithCommits.count,
            changed: projects.filter { !$0.facts.status.changes.isEmpty }.count,
            all: targetProjects.count
        )
    }

    /// What the last Merge of the workspace `workspace` of several repositories put in, a line per project:
    /// `api → main`; `nil` when it was not merged here or has commits again.
    package func groupMergedSummary(of workspace: WorkspaceModel) -> String? {
        guard let merged = groupFinish.mergedGroups[Self.key(workspace)], groupMergeBlock(of: workspace) == .merged
        else {
            return nil
        }
        return merged
    }

    /// The conflict that stopped the last Merge of the workspace `workspace` of several repositories, while
    /// nothing merged since; the footer names its project.
    package func groupConflict(of workspace: WorkspaceModel) -> ConflictFacts? {
        groupFinish.groupConflicts[Self.key(workspace)]
    }

    /// The conflict Review shows for the workspace `workspace` of several repositories: the last Merge's,
    /// while no merge or rebase stopped in one of its projects since and it still has commits to merge.
    package func shownGroupConflict(of workspace: WorkspaceModel) -> ConflictFacts? {
        groupMergeBlock(of: workspace) == nil ? groupConflict(of: workspace) : nil
    }

    /// Shows "Can't merge cleanly" again for the conflict the footer names.
    package func showGroupConflict(of workspace: WorkspaceModel) {
        guard let conflict = groupConflict(of: workspace) else { return }
        show(.conflict(conflict))
    }

    /// The review of the project of a conflict of a workspace of several repositories whose worktree is not
    /// the folder's own, shown in this window; `nil` for the folder's own and for a workspace of one.
    func memberReview(of facts: ConflictFacts) -> ReviewStore? {
        guard facts.group != nil, let project, !project.copies.contains(where: { $0 === facts.workspace }) else {
            return nil
        }
        guard let store = project.members.first(where: { $0.copies.contains { $0 === facts.workspace } }) else {
            return nil
        }
        return center?.presentedStore(for: store)
    }

    /// The workspace of several repositories `workspace` is a project of, with the review of the folder; `nil`
    /// for a workspace of one.
    func groupHolding(_ workspace: WorkspaceModel) -> (review: ReviewStore, group: WorkspaceModel)? {
        guard let project else { return nil }
        let root = project.owner ?? project
        let group =
            project.owner == nil
            ? (project.groups.workspaceGroup(of: workspace) != nil ? workspace : nil)
            : root.groups.groupWorkspace(withMemberAt: workspace.path)
        guard let group, let review = center?.store(for: root) else { return nil }
        return (review, group)
    }

    /// The merge or rebase stopped in a project of the reviewed workspace of several repositories, with the
    /// project's name and worktree; `nil` when none is.
    package var stoppedInTargetProject: StoppedProject? {
        guard let target, isGroup(target), let project else { return nil }
        for member in project.groupMembers(of: target) {
            if let stopped = member.worktree.stoppedOperation {
                return StoppedProject(name: member.place.name, worktree: member.worktree, operation: stopped)
            }
        }
        return nil
    }

    /// Resolve… of the bar over a workspace of several repositories: Conflicts of the project where the merge
    /// or rebase stopped.
    package func openTargetProjectConflicts() async {
        guard let stopped = stoppedInTargetProject, let review = review(ofWorktree: stopped.worktree) else { return }
        await review.conflicts.openConflicts(of: stopped.worktree)
    }

    /// What Abort of the bar over a workspace of several repositories asks first, `nil` when it asks nothing.
    package func targetProjectAbortQuestion() async -> ConflictsQuestion? {
        guard let stopped = stoppedInTargetProject, let review = review(ofWorktree: stopped.worktree) else {
            return nil
        }
        return await review.conflicts.stoppedAbortQuestion(of: stopped.worktree)
    }

    /// Abort of the bar over a workspace of several repositories: undoes `operation` in its project.
    package func abortTargetProject(operation: GitOperation) async {
        guard let stopped = stoppedInTargetProject, let review = review(ofWorktree: stopped.worktree) else { return }
        await review.conflicts.abortStopped(stopped.worktree, operation: operation)
    }

    /// The review of the store that lists `worktree`: this one for the folder's own, a member's otherwise.
    private func review(ofWorktree worktree: WorkspaceModel) -> ReviewStore? {
        guard let project else { return nil }
        if project.copies.contains(where: { $0 === worktree }) { return self }
        guard let store = project.members.first(where: { $0.copies.contains { $0 === worktree } }) else { return nil }
        return center?.presentedStore(for: store)
    }
}
