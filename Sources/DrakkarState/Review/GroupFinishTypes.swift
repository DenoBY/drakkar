import DrakkarModel
import DrakkarProtocol
import Foundation

/// One project of a workspace of several repositories as its Merge or Push sees it.
package struct GroupFinishProject {
    package var place: CopyProject
    /// The project's worktree in the workspace, as the store that reads its repository lists it.
    package var worktree: WorkspaceModel
    /// The store that reads the project's repository: the folder's own for the root, else its member.
    package var store: ProjectStore
    // swiftlint:disable:previous whole_store_carried - carries a repository's store to its merge and removal
    /// The branch checked out in the worktree.
    package var branch: String
    /// Where the project's Merge goes: its main checkout's branch, or the parent workspace's worktree of the
    /// project for a child.
    package var into: MergeTarget
    /// Commits of the branch not in ``into``, newest first.
    package var commits: [Commit]
    /// Tip of the branch when it was read; Merge takes this commit, not one made since.
    package var tip: String?
    /// Uncommitted files of the target's folder: set aside during the merge into a main checkout, a refusal
    /// for a parent workspace.
    package var uncommittedInTarget: Int

    /// The project's name: `web`.
    package var name: String { place.name }
}

/// What the Merge dialog of a workspace of several repositories shows: each project with commits and where
/// it goes; projects without commits stay out.
package struct GroupMergeFacts {
    /// The workspace's row in the folder's project.
    package var workspace: WorkspaceModel
    /// The branch every project of the workspace is on.
    package var branch: String
    /// The projects that merge, in the workspace's order.
    package var projects: [GroupFinishProject]
    /// The projects without commits of their own, which the merge leaves out: `docs`.
    package var leftOut: [String]
    /// Why Merge does not run, naming the project; `nil` when it can.
    package var refusal: String?
    /// Unsent review notes of the workspace.
    package var unsentNotes: Int
    /// What the branch did, the subject of every merge commit an agent asked for; `nil` keeps each
    /// project's default.
    package var title: String?
    /// A merge commit or a squash in every project; a rebase is never offered, as a rebased branch cannot be
    /// put back should a later project fail.
    package var way = MergeWay.mergeCommit
    /// What this Mac's host read, which the dialog's Merge confirms; `nil` for an agent's merge.
    var read: GroupMergeDialogFacts?
    /// The workspace's record when it was read.
    var group: WorkspaceGroup?
}

/// What Retry of a notice about a workspace of several repositories does again.
package nonisolated enum GroupRetry: Sendable, Hashable {
    /// Opens the Merge dialog again.
    case merge
    /// Pushes the projects with these prefixes again.
    case push(prefixes: [String])
}

/// The notice after a Merge or Push of a workspace of several repositories: a line per
/// project, and Retry for the ones that failed.
package nonisolated struct GroupFinishReport: Sendable, Hashable {
    package var title: String
    /// The workspace's folder.
    package var workspace: URL
    package var projects: [GroupProjectEnd]
    /// `nil` when nothing is left to do again.
    package var retry: GroupRetry?
    /// Why nothing was tried, naming the project; `nil` once git ran.
    package var reason: String?
    /// The workspace went after its merge.
    package var deleted = false
    /// Why the workspace stayed although Delete was asked for.
    package var kept: String?
    /// Brings back the workspace the merge deleted into the trash.
    package var undo: DeleteUndo?

    /// True when every project went as asked.
    package var succeeded: Bool { projects.allSatisfy(\.succeeded) }
}

extension ConflictFacts {
    /// The tooltip of the Changes panel's last line after the merge of a workspace of several repositories stopped
    /// here: `Merge stopped: conflict in web/README.md · api not merged`, naming what became of the other projects.
    package var stoppedNote: String {
        let prefix = project.map { $0 + "/" } ?? ""
        var parts = ["Merge stopped: conflict in " + files.map { prefix + $0.path }.joined(separator: ", ")]
        if !putBack.isEmpty { parts.append(putBack.joined(separator: ", ") + " put back") }
        if !notMerged.isEmpty { parts.append(notMerged.joined(separator: ", ") + " not merged") }
        return parts.joined(separator: " · ")
    }
}

/// How many projects Merge of a workspace of several repositories names: those with
/// commits, as they are the ones that go; before any, those with changes, which a Commit gives commits;
/// before those, every project.
package enum GroupFinishCount {
    /// The count for a workspace of `all` projects.
    package static func of(withCommits: Int, changed: Int, all: Int) -> Int {
        withCommits > 0 ? withCommits : changed > 0 ? changed : all
    }
}
