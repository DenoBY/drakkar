import Foundation

extension WorkspaceRemovals {
    /// Drops the "merged" state of a workspace whose branch got new commits since the merge, or whose
    /// target branch no longer holds the merge (it was reset or rewritten there).
    func forgetMergeIfMoved(_ workspace: WorkspaceModel) async {
        guard let tip = workspace.mergedTip, let target = delegate?.mergeTarget(of: workspace).branch else { return }
        let commit = workspace.mergeCommit
        do {
            let git = services.git
            let head = try await git.status(in: workspace.path).head
            var lost = false
            if head == tip, let commit {
                do {
                    lost = try await git.commitCount("\(target)..\(commit)", in: model.project.root) > 0
                } catch {
                    // The commit was collected after a reset, or the target branch is gone: nothing holds it.
                    lost = true
                }
            }
            // Read after await: a merge that finished meanwhile set a new tip.
            guard workspace.mergedTip == tip, workspace.mergeCommit == commit, head != tip || lost else { return }
            workspace.markMerged(tip: nil)
            delegate?.noteMergeUndoneInBacklog(workspace)
        } catch {
            Self.log.error("Checking a merged workspace failed", error: error)
        }
    }
}
