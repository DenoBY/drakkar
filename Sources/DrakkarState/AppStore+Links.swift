import DrakkarCore
import Foundation

extension AppStore {
    /// Returns the linked workspace `workspace` belongs to, `nil` when it is not linked.
    ///
    /// The link id the worktree's marker carries wins; a worktree without one is found by its path.
    package func link(of workspace: WorkspaceModel) -> WorkspaceLink? {
        if let id = workspace.linkID, let link = links.first(where: { $0.id == id }) {
            return link
        }
        return links.first { $0.member(at: workspace.path) != nil }
    }

    /// Returns the other repositories' worktrees of the linked workspace `workspace` belongs to.
    ///
    /// - Returns: The folders `claude` gets with `--add-dir`, in link order; empty when not linked.
    package func linkedDirectories(for workspace: WorkspaceModel) -> [URL] {
        link(of: workspace)?.others(than: workspace.path).map(\.worktree) ?? []
    }
}
