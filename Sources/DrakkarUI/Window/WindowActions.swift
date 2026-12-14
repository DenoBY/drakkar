import AppKit
import DrakkarModel
import DrakkarState

/// What Review does for the window: its mode on a copy, a branch, a file or a commit, and a workspace row's
/// Rollback, Merge, Push and Delete.
package enum ReviewAction {
    /// The Review mode on the changes of a workspace, or of the main checkout.
    case review(ProjectStore, WorkspaceModel)
    /// The Review mode on a copy's own changes, as its row's counts and the Review of its menu ask: a commit open
    /// there gives way to them.
    case reviewChanges(ProjectStore, WorkspaceModel)
    /// The Review mode on your branch compared with a branch, as picking it in the base list: Diff with of a
    /// branch's menu; the project is the branch's repository, a project of a folder of several for its own branch.
    case reviewAgainst(ProjectStore, branch: String)
    /// The Review mode on one file of a workspace's or main checkout's changes.
    case reviewFile(ProjectStore, WorkspaceModel, path: String)
    /// Open in Review of the Git log: a commit in the Review of the copy in front, at a file of it, a path in the
    /// commit's repository, when given; a merge commit against the parent given, its first when `nil`.
    case reviewCommit(ProjectStore, Commit, file: String?, parent: String?)
    /// Rollback Changes on a copy's uncommitted changes, the files of a scope checked: Rollback… in the Files tree.
    case rollback(ProjectStore, WorkspaceModel, ReviewScope)
    /// After a commit in a copy, so what shows that copy reads it again.
    case committed(ProjectStore, WorkspaceModel)
    /// Merge into main… from a workspace row.
    case merge(ProjectStore, WorkspaceModel)
    /// Push branch from a workspace row.
    case pushWorkspace(ProjectStore, WorkspaceModel)
    /// Delete workspace… from a workspace row.
    case deleteWorkspace(ProjectStore, WorkspaceModel)
}

/// Performs every ``ReviewAction`` of the window.
package protocol ReviewPerformer: AnyObject {
    func perform(_ action: ReviewAction)
}
