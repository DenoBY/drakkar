#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a workspace's Merge goes: its parent workspace's branch while that workspace is there, else
/// the branch it was made from.
///
/// One rule wherever it is worked out: the window from its lists (``of(_:holder:)``), a host's engine from the
/// worktrees and markers on its disk.
package struct MergeTarget: Sendable, Hashable, Codable {
    /// The branch the workspace goes into.
    package var branch: String
    /// The folder git merges in: the parent workspace's worktree or the main checkout; for a branch checked
    /// out nowhere or in another folder, the main checkout, where git reads the repository.
    package var folder: URL
    /// True for a parent workspace, false for the main checkout.
    package var isParent: Bool
    /// Where ``branch`` is checked out.
    package var checkout = MergeTargetCheckout.inFolder

    package init(branch: String, folder: URL, isParent: Bool, checkout: MergeTargetCheckout = .inFolder) {
        self.branch = branch
        self.folder = folder
        self.isParent = isParent
        self.checkout = checkout
    }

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

    /// Where the workspace's synced agent files go back to: its target's folder at its branch.
    ///
    /// - Parameter goneParent: The folder of the parent workspace it was made from once that parent is gone for good:
    ///   a record that names it takes this base instead.
    /// - Returns: The base.
    package func agentFilesBase(replacing goneParent: URL?) -> AgentFilesBase {
        AgentFilesBase(folder: folder, ref: branch, replacing: goneParent)
    }
}

/// Where the branch a workspace merges into is checked out.
package enum MergeTargetCheckout: Sendable, Hashable, Codable {
    /// In ``MergeTarget/folder``: git merges there.
    case inFolder
    /// Nowhere: git writes the merge without a working copy and moves the branch.
    case nowhere
    /// In another folder, named so: Merge refuses, as moving the branch would leave that folder's files behind.
    case elsewhere(String)
}

/// What decides where a workspace's Merge goes, as the lists of its project know it.
package struct MergeTargetFacts: Sendable, Hashable {
    /// The parent workspace the workspace was made from, while it is listed and its folder is there.
    package struct Parent: Sendable, Hashable {
        package var folder: URL
        /// The branch checked out there, or the one a rebase stopped there replays; `nil` on a detached HEAD.
        package var workingBranch: String?

        package init(folder: URL, workingBranch: String?) {
            self.folder = folder
            self.workingBranch = workingBranch
        }
    }

    /// Root of the main checkout.
    package var root: URL
    /// The branch checked out in the main checkout, `nil` on a detached HEAD.
    package var mainBranch: String?
    /// That branch, or the one a rebase stopped there replays.
    package var mainWorkingBranch: String?
    package var parent: Parent?
    /// The ref its marker records it was made from, for a workspace made from the main checkout; `nil` for one made
    /// from a workspace and one without a marker.
    package var recordedBase: String?
    /// The local branches as the last read found them, `nil` before one.
    package var localBranches: Set<String>?

    package init(
        root: URL,
        mainBranch: String?,
        mainWorkingBranch: String?,
        parent: Parent?,
        recordedBase: String?,
        localBranches: Set<String>?
    ) {
        self.root = root
        self.mainBranch = mainBranch
        self.mainWorkingBranch = mainWorkingBranch
        self.parent = parent
        self.recordedBase = recordedBase
        self.localBranches = localBranches
    }
}

extension MergeTarget {
    /// Where Merge of a workspace goes.
    ///
    /// A workspace made from another goes into the branch checked out in that parent while it is there. A
    /// parent on a detached HEAD has no branch to merge into, so main takes its place; one detached by a
    /// rebase stopped in it keeps the branch that rebase replays.
    ///
    /// Any other workspace goes into its base, the local branch it was made from: checked out in the main
    /// checkout, the merge runs there; checked out nowhere, git writes it without a folder; checked out in
    /// another folder, Merge refuses and names it. A base that is no local branch the last read found
    /// (`origin/main`, a tag, a commit, none recorded) goes into the main checkout's branch.
    ///
    /// - Parameters:
    ///   - facts: What the lists know of the workspace and its project.
    ///   - holder: Returns what a refusal calls the copy other than the workspace that has `branch` checked out, `nil`
    ///     when none has.
    /// - Returns: The target.
    package static func of(_ facts: MergeTargetFacts, holder: (_ branch: String) -> String?) -> MergeTarget {
        if let parent = facts.parent, let branch = parent.workingBranch {
            return MergeTarget(branch: branch, folder: parent.folder, isParent: true)
        }
        let here = MergeTarget(branch: facts.mainBranch ?? "HEAD", folder: facts.root, isParent: false)
        guard let base = facts.recordedBase, base != here.branch, base != facts.mainWorkingBranch else {
            return here
        }
        var target = here
        target.branch = base
        if let place = holder(base) {
            target.checkout = .elsewhere(place)
            return target
        }
        guard facts.localBranches?.contains(base) == true else { return here }
        target.checkout = .nowhere
        return target
    }
}
