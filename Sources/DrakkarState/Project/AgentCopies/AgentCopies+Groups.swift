import DrakkarModel
import DrakkarServices
import Foundation

/// A subagent's copy that ``AgentCopies/cleanForRemoval(_:)`` found clean, with what its removal needs.
struct CleanCopy {
    let copy: WorkspaceModel
    let marker: DrakkarWorktreeMarker
    /// The commit the check read; its branch goes only while it is still there.
    let head: String
    /// The branch or commit of its parent that holds its work.
    let parentRef: String
}

/// The row of a subagent's copy of a workspace of a folder of several repositories without git: the copy's
/// folder, where the subagent works, standing for the copies of all its projects.
struct GroupCopyRow {
    let model: WorkspaceModel
    /// The workspace the copy was made of.
    let group: UUID
    /// The workspace's folder, normalized, which the row is shown under.
    let workspace: String
}

/// A subagent's copy of a workspace of several repositories as its row stands for it.
struct GroupCopy {
    /// The copy's folder, where its subagent works.
    let folder: URL
    let group: WorkspaceGroup
    /// The copy of each project, with the store that lists it.
    let parts: [(store: any GroupCopyLister, copy: WorkspaceModel)]
}

/// A project's store that lists a project's copy of a subagent's copy of several repositories, as the copy's
/// checks and removal reach it.
@MainActor
protocol GroupCopyLister: AnyObject {
    var model: ProjectModel { get }
    var watch: ProjectWatch { get }
    var agentCopies: AgentCopies { get }
    var worktrees: ProjectWorktrees { get }
    func refreshGit() async
}

extension ProjectStore: GroupCopyLister {}

extension AgentCopies {
    /// The subagents' copies of the workspace of several repositories at `folder` that only its projects'
    /// stores list, one row per copy at the copy's folder (``GroupCopyRow``).
    ///
    /// A root that is a repository lists its own copy of each, which is the copy's folder; a root without
    /// git has none, and gets a row of its own for each.
    func groupCopies(under folder: URL) -> [WorkspaceModel] {
        guard let delegate, let workspace = delegate.workspace(at: folder),
            let group = groups.workspaceGroup(of: workspace)
        else { return [] }
        var shown = Set((model.agentWorktrees[folder] ?? []).map { PathKey.normalized($0.path) })
        var rows: [WorkspaceModel] = []
        for member in group.members {
            let project = PathKey.normalized(member.project)
            guard let store = groups.members.first(where: { PathKey.normalized($0.model.project.root) == project })
            else {
                continue
            }
            let worktree = PathKey.normalized(member.worktree)
            let copies = store.model.agentWorktrees.first { PathKey.normalized($0.key) == worktree }?.value ?? []
            for copy in copies {
                let holder = WorkspaceGroup.copyFolder(of: copy.path, project: member.project, root: group.root)
                guard shown.insert(PathKey.normalized(holder)).inserted else { continue }
                rows.append(groupCopyRow(at: holder, like: copy, of: group, under: folder))
            }
        }
        keepGroupCopyRows(under: PathKey.normalized(folder), only: shown)
        return rows
    }

    /// True when the row `copy` stands for a subagent's copy of a workspace of several repositories, which goes
    /// only as a whole.
    package func isGroupCopy(_ copy: WorkspaceModel) -> Bool {
        groupCopy(of: copy) != nil
    }

    /// The subagent's copy of a workspace of several repositories that the row `copy` stands for: the row of
    /// a root without git, or the root's own copy; `nil` for any other copy and in a project's own store.
    func groupCopy(of copy: WorkspaceModel) -> GroupCopy? {
        guard delegate?.isMember == false, case .multiRepo = model.repository, let app else { return nil }
        if let row = groupCopyRow(of: copy),
            let group = app.groupsApp.all.first(where: { $0.id == row.group })
        {
            return GroupCopy(
                folder: copy.path,
                group: group,
                parts: app.groupsApp.groupCopyParts(in: copy.path, of: group)
            )
        }
        guard let marker = subagentMarker(of: copy), let id = marker.groupID,
            let group = app.groupsApp.all.first(where: { $0.id == id })
        else { return nil }
        let project = URL(filePath: marker.projectRoot, directoryHint: .isDirectory)
        let folder = WorkspaceGroup.copyFolder(of: copy.path, project: project, root: group.root)
        return GroupCopy(folder: folder, group: group, parts: app.groupsApp.groupCopyParts(in: folder, of: group))
    }
}
