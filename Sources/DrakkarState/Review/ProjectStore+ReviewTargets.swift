import DrakkarCore
import Foundation

extension ProjectStore {
    /// The agent copies under `parent` the Review target list shows, and how many clean ones it leaves out.
    ///
    /// A copy is listed while it holds work or something runs in it; `current` is listed whatever it
    /// holds, so the target is always in the list. Missing copies are left out silently: there is
    /// nothing to review (board Git, "Proposal — agent worktrees in the Review target list").
    ///
    /// - Parameters:
    ///   - parent: The main checkout or a workspace.
    ///   - current: The review's target.
    /// - Returns: The copies to list, in the sidebar's order, and the count of clean ones left out.
    package func reviewCopies(
        under parent: WorkspaceModel,
        current: WorkspaceModel?
    ) -> (shown: [WorkspaceModel], cleanLeftOut: Int) {
        var shown: [WorkspaceModel] = []
        var cleanLeftOut = 0
        for copy in agentWorktrees[parent.path] ?? [] {
            if copy === current {
                shown.append(copy)
            } else if copy.availability == .present {
                switch copy.copyState ?? .clean {
                case .clean, .merged: cleanLeftOut += 1
                case .working, .abandoned, .unmerged, .noAgentRunning: shown.append(copy)
                }
            }
        }
        return (shown, cleanLeftOut)
    }
}
