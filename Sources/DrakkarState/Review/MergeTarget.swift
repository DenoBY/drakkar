import DrakkarModel
import DrakkarServices
import Foundation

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

    /// Where Merge of `workspace` goes, by the rule of ``MergeTarget/of(_:holder:)`` over the lists.
    package func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget {
        let facts = MergeTargetFacts(
            root: project.root,
            mainBranch: main.branch,
            mainWorkingBranch: main.workingBranch,
            parent: mergeParent(of: workspace).map {
                MergeTargetFacts.Parent(folder: $0.path, workingBranch: $0.workingBranch)
            },
            recordedBase: recordedBase(of: workspace),
            localBranches: localBranches
        )
        return MergeTarget.of(facts) { base in
            copies.first { $0 !== workspace && $0.workingBranch == base }.map(place(of:))
        }
    }

    /// The ref `workspace` was made from, as its marker records it, for a workspace made from the main
    /// checkout; `nil` for any other copy, one made from a workspace, and one without a marker.
    func recordedBase(of workspace: WorkspaceModel) -> String? {
        guard workspace.isWorkspace, workspace.markerParent == nil else { return nil }
        return workspaceMarker(of: workspace)?.base
    }

    /// What a refusal calls the copy a branch is checked out in: a workspace's name, the workspace of several
    /// repositories a project's worktree belongs to, else the folder's path.
    private func place(of copy: WorkspaceModel) -> String {
        guard copy.isWorkspace else { return copy.path.path(percentEncoded: false) }
        return owner?.groupWorkspace(withMemberAt: copy.path)?.name ?? copy.name
    }

    /// What a refusal of a Merge calls each copy of the project, by normalized path, as ``mergeTarget(of:)`` names the
    /// one its target is checked out in: this Mac's host names them so.
    func mergePlaceNames() -> [String: String] {
        Dictionary(copies.map { (PathKey.normalized($0.path), place(of: $0)) }) { first, _ in first }
    }

    /// Reads the local branches again while a workspace's base is checked out nowhere, as far as the lists
    /// know: ``mergeTarget(of:)`` merges into such a base only once a read found it a local branch.
    func readLocalBranches() async {
        let held = Set(([main] + copies).compactMap(\.workingBranch))
        guard workspaces.contains(where: { recordedBase(of: $0).map { !held.contains($0) } ?? false }) else { return }
        let refs: [BranchRef]
        do {
            refs = try await services.git.refs(in: project.root)
        } catch {
            gitLog.error("Local branches unread", error: error)
            return
        }
        let names = Set(refs.filter { $0.kind == .local }.map(\.name))
        if localBranches != names { localBranches = names }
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
