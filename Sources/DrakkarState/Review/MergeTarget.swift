import DrakkarCore
import Foundation

/// Where a workspace's Merge goes: its parent workspace's branch while that workspace is there, else
/// the main checkout's branch.
package nonisolated struct MergeTarget: Sendable, Hashable {
    /// The branch the workspace goes into.
    package var branch: String
    /// The folder git merges in: the parent workspace's worktree or the main checkout.
    package var folder: URL
    /// True for a parent workspace, false for the main checkout.
    package var isParent: Bool

    /// The name Merge is titled with: the main branch as it is, a parent's branch without its type,
    /// `login-redirect` for `feature/login-redirect`.
    package var name: String {
        isParent ? BranchName.withoutType(branch) : branch
    }
}

/// Why Merge does not run.
package nonisolated enum MergeRefusal: Sendable, Hashable {
    /// The parent workspace holds uncommitted changes. Its agent may be working there, so they are not
    /// put aside as the main checkout's are.
    case parentHasUncommittedChanges
    /// The branch adds a symbolic link at an agent root, such as `.claude`, that the target does not
    /// have: git would put it in place of the target's own ignored files there, which would be lost.
    case addsAgentFileLink(path: String, target: String)
    /// A merge or rebase stopped halfway in the parent workspace `parent`: git would merge into it unfinished.
    case parentStopped(parent: String, isMerge: Bool)

    /// The reason shown in the Merge dialog and its notice.
    package var reason: String {
        switch self {
        case .parentHasUncommittedChanges: "Parent has uncommitted changes — commit first"
        case .addsAgentFileLink(let path, let target):
            "The branch adds \(path) as a link — merging it would replace \(target)'s own \(path) and lose "
                + "its files. Remove the link from the branch first"
        case .parentStopped(let parent, let isMerge):
            "\(parent) is in the middle of a \(isMerge ? "merge" : "rebase") — finish or abort it first"
        }
    }

    /// The short reason on the right of the Merge row of Review's menu.
    package var note: String {
        switch self {
        case .parentHasUncommittedChanges: "Commit parent first"
        case .addsAgentFileLink: "Remove the link first"
        case .parentStopped(_, let isMerge): isMerge ? "Parent is merging" : "Parent is rebasing"
        }
    }
}

extension ProjectStore {
    /// The marker Drakkar left in a worktree's gitdir, as the last worktree list read it.
    package func workspaceMarker(of copy: WorkspaceModel) -> DrakkarWorktreeMarker? {
        let key = PathKey.normalized(copy.path)
        return inventory?.entries.first { PathKey.normalized($0.worktree.path) == key }?.marker
    }

    /// The workspace `workspace` was made from, while it is there; `nil` for one made from the main
    /// checkout or whose parent is gone.
    package func mergeParent(of workspace: WorkspaceModel) -> WorkspaceModel? {
        workspace.isWorkspace ? parentWorkspace(of: workspace) : nil
    }

    /// Where Merge of `workspace` goes.
    ///
    /// It is the branch checked out in its parent workspace, else the main checkout's. A parent on a
    /// detached HEAD has no branch to merge into, so main takes its place; one detached by a rebase stopped
    /// in it keeps the branch that rebase replays.
    package func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget {
        if let parent = mergeParent(of: workspace), let branch = parent.workingBranch {
            return MergeTarget(branch: branch, folder: parent.path, isParent: true)
        }
        return MergeTarget(branch: main.branch ?? "HEAD", folder: project.root, isParent: false)
    }

    /// The folder of the agent that asked for `workspace`, the `X` of "Created by claude in X"; `nil`
    /// for one a person made.
    ///
    /// The one answer the row's hint and Run this setup? give: the parent's `ws-N` while it is listed
    /// and after it is gone, the main checkout's branch for an agent there.
    package func creatorName(of workspace: WorkspaceModel) -> String? {
        guard workspace.createdBy == .agent else { return nil }
        guard let parent = workspace.markerParent else { return mainName }
        let key = PathKey.normalized(parent)
        if key == PathKey.normalized(main.path) { return mainName }
        return copies.first { PathKey.normalized($0.path) == key }?.folderName ?? parent.lastPathComponent
    }
}
