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

    /// The reason shown in the Merge dialog and its notice.
    package var reason: String {
        switch self {
        case .parentHasUncommittedChanges: "Parent has uncommitted changes — commit first"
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
    /// detached HEAD has no branch to merge into, so main takes its place.
    package func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget {
        if let parent = mergeParent(of: workspace), let branch = parent.branch {
            return MergeTarget(branch: branch, folder: parent.path, isParent: true)
        }
        return MergeTarget(branch: main.branch ?? "HEAD", folder: project.root, isParent: false)
    }

    /// The commit message a merge of `workspace` into `target` starts with.
    ///
    /// - Parameters:
    ///   - workspace: The workspace that goes in.
    ///   - branch: Its branch.
    ///   - target: The branch it goes into.
    /// - Returns: `Merge <branch> into <target>`, with the task and the agent that asked for it in the body.
    func mergeMessage(of workspace: WorkspaceModel, branch: String, into target: String) -> ChildMergeMessage {
        let marker = workspaceMarker(of: workspace)
        return ChildMergeMessage(
            branch: branch,
            target: target,
            task: marker?.task,
            createdBy: marker?.createdBy ?? .user,
            parentName: marker.map { creatorFolderName(parent: $0.parent.map(Self.folderURL)) }
        )
    }

    /// The folder of the agent that asked for `workspace`, the `X` of "Created by claude in X"; `nil`
    /// for one a person made.
    ///
    /// The one answer the row's hint, Run this setup? and the merge message give: the parent's `ws-N`
    /// while it is listed and after it is gone, the main checkout's branch for an agent there.
    package func creatorName(of workspace: WorkspaceModel) -> String? {
        guard workspace.createdBy == .agent else { return nil }
        return creatorFolderName(parent: workspace.markerParent)
    }

    private func creatorFolderName(parent: URL?) -> String {
        guard let parent else { return mainName }
        let key = PathKey.normalized(parent)
        if key == PathKey.normalized(main.path) { return mainName }
        return copies.first { PathKey.normalized($0.path) == key }?.folderName ?? parent.lastPathComponent
    }

    private static func folderURL(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }
}
