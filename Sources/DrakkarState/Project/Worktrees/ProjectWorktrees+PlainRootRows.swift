import DrakkarModel
import Foundation

/// The rows of the workspaces of a folder of several repositories that is no repository itself: no worktree list
/// names their folders, so the records do.
extension ProjectWorktrees {
    /// Puts a row per workspace in a root without git, which no worktree list names, and tells of the folders
    /// gone on a server.
    ///
    /// - Parameters:
    ///   - groups: The records of the root's workspaces.
    ///   - present: Whether their folders are there; one it leaves out stays as it was.
    func listGroups(_ groups: [WorkspaceGroup], present: [String: Bool]) {
        let wasPresent = model.presentWorkspaces
        listRows(of: groups, present: present)
        delegate?.tellWorkspacesLost(present: wasPresent)
        creations.holdRestored()
    }

    /// Puts a row per workspace in a root without git as ``listGroups(_:present:)`` does.
    private func listRows(of groups: [WorkspaceGroup], present: [String: Bool]) {
        let known = Dictionary(model.workspaces.map { (PathKey.normalized($0.path), $0) }) { first, _ in first }
        let savedNames = app?.preferencesApp.preferences(for: model.project.root).workspaceNames ?? [:]
        var next: [WorkspaceModel] = []
        for group in groups {
            let key = PathKey.normalized(group.folder)
            let model =
                known[key]
                ?? WorkspaceModel(path: group.folder, isMain: false, branch: group.branch, folderName: group.name)
            if known[key] == nil {
                model.rename(savedNames[key])
                // No marker keeps the folder's origin: the record does, so a child stays under its parent.
                model.record.update(
                    origin: WorkspaceOrigin(
                        parent: group.parent,
                        parentBranch: nil,
                        task: group.task,
                        createdBy: group.createdBy
                    )
                )
            }
            model.record.groupID = group.id
            model.update(branch: group.branch)
            if model.record.ports == nil, let ports = memberPorts(of: group) { model.record.update(ports: ports) }
            if model.record.requester == AgentRequester(), let requester = memberRequester(of: group) {
                model.record.requester = requester
            }
            syncMerged(model)
            if present[key] == false {
                guard !self.model.tabs(for: model).isEmpty else { continue }
                model.markMissing()
            }
            next.append(model)
        }
        // A row whose record went keeps its tabs until they close.
        for model in self.model.workspaces
        where !next.contains(where: { $0 === model }) && !self.model.tabs(for: model).isEmpty {
            model.markMissing()
            next.append(model)
        }
        forgetGoneNames(savedNames, keeping: Set(next.map { PathKey.normalized($0.path) }))
        defer {
            watch.copiesWereListed = true
            delegate?.copiesListed()
        }
        guard next.map(\.path) != model.workspaces.map(\.path) else { return }
        let kept = Set(next.map { PathKey.normalized($0.path) })
        let gone = model.workspaces.filter { !kept.contains(PathKey.normalized($0.path)) }
        model.workspaces = next
        for workspace in gone { forgetWorkspaceState(at: workspace.path) }
        rebuildWorkspaceTree()
    }

    /// Marks the row of a workspace of a root without git merged once its projects with commits went in.
    ///
    /// The projects' rows tell it: the folder has no worktree of its own. A project with new commits since
    /// takes it back; a project its store has not listed yet changes nothing.
    private func syncMerged(_ model: WorkspaceModel) {
        guard let group = groups.workspaceGroup(of: model) else { return }
        let rows = (delegate?.groupMembers(of: model) ?? []).map(\.worktree)
        guard !rows.isEmpty, rows.count == group.members.count else { return }
        let merged = rows.filter(\.isMerged)
        if let first = merged.first, rows.allSatisfy({ $0.isMerged || $0.commitsAhead == 0 }) {
            if !model.isMerged {
                model.markMerged(tip: first.mergedTip, commit: first.mergeCommit)
                delegate?.noteMergedInBacklog(model, commit: first.mergeCommit, wholeGroup: true)
            }
        } else if model.isMerged, rows.contains(where: { !$0.isMerged && ($0.commitsAhead ?? 0) > 0 }) {
            model.markMerged(tip: nil)
            delegate?.noteMergeUndoneInBacklog(model)
        }
    }

    /// The workspace's block of ports as the projects' markers keep it, `nil` until a member store read one.
    private func memberPorts(of group: WorkspaceGroup) -> PortBlock? {
        memberRecords(of: group).lazy.compactMap(\.ports).first
    }

    private func memberRequester(of group: WorkspaceGroup) -> AgentRequester? {
        memberRecords(of: group).map(\.requester).first { $0 != AgentRequester() }
    }

    private func memberRecords(of group: WorkspaceGroup) -> [WorkspaceRecord] {
        groups.members.flatMap(\.model.workspaces).map(\.record).filter { $0.groupID == group.id }
    }
}
