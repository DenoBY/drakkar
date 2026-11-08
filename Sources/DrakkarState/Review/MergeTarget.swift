import DrakkarModel
import DrakkarServices
import Foundation

/// Where a workspace's Merge goes: its parent workspace's branch while that workspace is there, else
/// the branch it was made from.
package nonisolated struct MergeTarget: Sendable, Hashable {
    /// The branch the workspace goes into.
    package var branch: String
    /// The folder git merges in: the parent workspace's worktree or the main checkout; for a branch checked
    /// out nowhere or in another folder, the main checkout, where git reads the repository.
    package var folder: URL
    /// True for a parent workspace, false for the main checkout.
    package var isParent: Bool
    /// Where ``branch`` is checked out.
    package var checkout = MergeTargetCheckout.inFolder

    /// The name Merge is titled with: the main branch as it is, a parent's branch without its type,
    /// `login-redirect` for `feature/login-redirect`.
    package var name: String {
        isParent ? BranchName.withoutType(branch) : branch
    }

    /// True for the branch checked out in the main checkout, which merges there with its changes put aside
    /// when the merge meets them.
    package var isMainCheckout: Bool {
        !isParent && checkout == .inFolder
    }

    /// The target as git merges into it: HEAD of its folder, or the branch itself when it is checked out
    /// nowhere.
    package var revision: String {
        checkout == .inFolder ? "HEAD" : "refs/heads/\(branch)"
    }

    /// Why Rebase is not offered, `nil` when it is: git rebases only where the branch is checked out.
    package var rebaseRefusal: String? {
        checkout == .nowhere ? Self.rebaseRefusal(into: branch) : nil
    }

    /// Why a rebase into `branch`, checked out nowhere, does not run.
    package static func rebaseRefusal(into branch: String) -> String {
        "\(branch) is not checked out anywhere — a rebase needs it checked out. Merge or squash instead"
    }
}

/// Where the branch a workspace merges into is checked out.
package nonisolated enum MergeTargetCheckout: Sendable, Hashable {
    /// In ``MergeTarget/folder``: git merges there.
    case inFolder
    /// Nowhere: git writes the merge without a working copy and moves the branch.
    case nowhere
    /// In another folder, named so: Merge refuses, as moving the branch would leave that folder's files behind.
    case elsewhere(String)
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
    /// The branch the workspace was made from is checked out in `place`, another workspace or folder: moving
    /// it would leave that folder's files behind, and merging there would go under its agent.
    case checkedOutElsewhere(branch: String, place: String)
    /// An agent works in the main checkout, named `name`, and the merge would put its files into the stash for
    /// `stash`: gone from the folder meanwhile, they would not come back over what it writes there.
    case targetAgentWorking(name: String, stash: MergeStashReason)

    /// The reason shown in the Merge dialog and its notice.
    package var reason: String {
        switch self {
        case .parentHasUncommittedChanges: "Parent has uncommitted changes — commit first"
        case .addsAgentFileLink(let path, let target):
            "The branch adds \(path) as a link — merging it would replace \(target)'s own \(path) and lose "
                + "its files. Remove the link from the branch first"
        case .parentStopped(let parent, let isMerge):
            "\(parent) is in the middle of a \(isMerge ? "merge" : "rebase") — finish or abort it first"
        case .checkedOutElsewhere(let branch, let place): "\(branch) is checked out in \(place)"
        case .targetAgentWorking(let name, .changes(let paths)):
            "\(name)'s agent is working on \(Self.listed(paths)), which this merge changes — try again "
                + "when it stops"
        case .targetAgentWorking(let name, .staged(let paths)):
            "\(name)'s agent is working, and the merge would put \(name)'s staged changes "
                + "(\(Self.listed(paths))) aside under it — try again when it stops"
        }
    }

    /// Up to three paths, then how many more.
    private static func listed(_ paths: [String]) -> String {
        let shown = paths.prefix(3).joined(separator: ", ")
        return paths.count > 3 ? "\(shown) and \(paths.count - 3) more" : shown
    }

    /// The short reason on the right of the Merge row of Review's menu.
    package var note: String {
        switch self {
        case .parentHasUncommittedChanges: "Commit parent first"
        case .addsAgentFileLink: "Remove the link first"
        case .parentStopped(_, let isMerge): isMerge ? "Parent is merging" : "Parent is rebasing"
        case .checkedOutElsewhere(_, let place): "Checked out in \(place)"
        case .targetAgentWorking: "Agent is working"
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
    /// A workspace made from another goes into the branch checked out in that parent while it is there. A
    /// parent on a detached HEAD has no branch to merge into, so main takes its place; one detached by a
    /// rebase stopped in it keeps the branch that rebase replays.
    ///
    /// Any other workspace goes into its base, the local branch it was made from: checked out in the main
    /// checkout, the merge runs there; checked out nowhere, git writes it without a folder; checked out in
    /// another folder, Merge refuses and names it. A base that is no local branch the last read found
    /// (`origin/main`, a tag, a commit, none recorded) goes into the main checkout's branch.
    package func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget {
        if let parent = mergeParent(of: workspace), let branch = parent.workingBranch {
            return MergeTarget(branch: branch, folder: parent.path, isParent: true)
        }
        let here = MergeTarget(branch: main.branch ?? "HEAD", folder: project.root, isParent: false)
        guard let base = recordedBase(of: workspace), base != here.branch, base != main.workingBranch else {
            return here
        }
        var target = here
        target.branch = base
        if let holder = copies.first(where: { $0 !== workspace && $0.workingBranch == base }) {
            target.checkout = .elsewhere(place(of: holder))
            return target
        }
        guard localBranches?.contains(base) == true else { return here }
        target.checkout = .nowhere
        return target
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

    /// Reads the local branches again while a workspace's base is checked out nowhere, as far as the lists
    /// know: ``mergeTarget(of:)`` merges into such a base only once a read found it a local branch.
    func readLocalBranches() async {
        let held = Set(([main] + copies).compactMap(\.workingBranch))
        guard workspaces.contains(where: { recordedBase(of: $0).map { !held.contains($0) } ?? false }) else { return }
        guard let refs = try? await services.git.refs(in: project.root) else { return }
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
