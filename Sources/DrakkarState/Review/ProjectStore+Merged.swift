import DrakkarCore
import Foundation

extension ProjectStore {
    /// Drops the "merged" state of a workspace whose branch got new commits since the merge.
    func forgetMergeIfMoved(_ workspace: WorkspaceModel) async {
        guard let tip = workspace.mergedTip else { return }
        do {
            let head = try await services.git.status(in: workspace.path).head
            if head != tip { workspace.markMerged(tip: nil) }
        } catch {
            Self.log.error("Checking a merged workspace failed: \(String(describing: error), privacy: .private)")
        }
    }
}
