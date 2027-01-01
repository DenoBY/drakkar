import DrakkarModel
import DrakkarServices
import Foundation

/// A commit the Changes panel shows in place of a copy's changes: Open in Review of the Git log.
struct OpenCommit {
    var commit: Commit
    /// The parent of a merge commit it is shown against, from its group in the Git log; `nil` for the first.
    var parent: String?
}

/// Review of one commit from the Git log, read-only: its files against its first parent, notes on its lines.
///
/// The commit belongs to the copy it opened in, one per copy; the copy's own changes come back with the × of the
/// commit chip. It does not outlive the project.
extension ReviewStore {
    /// The parent of the shown merge commit its diff is against, when it is not the first: a file of a parent's
    /// group in the Git log opened it.
    package var shownCommitParent: String? {
        changes?.openCommit?.parent
    }

    /// Shows `commit` against its parent in the Changes panel, in place of the changes of `workspace`; another
    /// commit open there gives way to it.
    ///
    /// - Parameters:
    ///   - workspace: The copy whose Review shows it and whose agent its notes go to.
    ///   - commit: The commit.
    ///   - file: A file of the commit to show in the preview tab, its path inside the commit's repository; `nil` opens
    ///     none.
    ///   - parent: The parent of a merge commit to show it against; `nil` for its first parent.
    package func review(_ workspace: WorkspaceModel, commit: Commit, file: String?, parent: String? = nil) {
        guard let project, project.repository.hasRepositories else { return }
        memory.openCommits[Self.key(workspace)] = OpenCommit(commit: commit, parent: parent)
        pick(workspace)
        project.windowMode.showChangesPanel()
        if let file { select(commitPlace(of: commit, in: workspace).prefix + file) }
    }

    /// The × of the commit chip: the panel shows the target's changes again as it left them, the same comparison and
    /// base; a tab of a file of the commit stays.
    package func closeCommit() {
        guard shownCommit != nil else { return }
        showOwnChanges()
    }

    package func showOwnChanges() {
        guard let target, comparison.isReadOnly else { return }
        leaveCommit(of: target)
        pick(target, branch: nil)
    }

    /// The repository of `workspace` that holds `commit`, and where its files' paths start in the copy: the copy
    /// itself in a copy of one repository; in a copy of several, the commit's project, else that project's main
    /// checkout when the copy has no worktree of it.
    func commitPlace(of commit: Commit, in workspace: WorkspaceModel) -> CopyProject {
        guard let project else {
            return CopyProject(name: "", prefix: "", folder: workspace.path, root: workspace.path)
        }
        let places = project.projects(of: workspace)
        guard !places.isEmpty else {
            return CopyProject(name: "", prefix: "", folder: workspace.path, root: workspace.path)
        }
        let own = places.first { commit.project == nil ? $0.prefix.isEmpty : $0.name == commit.project }
        if let own { return own }
        let main = project.projects(of: project.main).first { $0.name == commit.project }
        return main ?? CopyProject(name: "", prefix: "", folder: workspace.path, root: workspace.path)
    }
}
