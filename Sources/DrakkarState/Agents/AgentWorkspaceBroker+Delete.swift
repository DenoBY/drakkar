import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension AgentWorkspaceBroker {
    /// `delete_workspace`, which this Mac's host answers: Review's Delete of one workspace of the caller's project,
    /// without a merge, for an agent the user asked to delete it.
    ///
    /// The window finds the workspace the call names by the rule the host goes by, holds it for the Delete and tells
    /// what only it knows; the host decides and words the answer, and the window shows what it did as Review's own
    /// Delete, with Undo. Without the window's Review, or a workspace it finds, the host refuses.
    func deleteWorkspace(_ arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        let tool = DrakkarMCPTools.deleteWorkspace
        guard let app, info(forAgent: agentID) != nil else { return refusal(forAgent: agentID) }
        await app.services.preferences?.flush()
        await app.groupRecords.flush()
        // Re-check after await: the pane may have closed or retired meanwhile, or moved to another workspace's tab.
        guard let info = info(forAgent: agentID) else { return refusal(forAgent: agentID) }
        let project = info.project
        guard case .workspace(let workspace) = target(of: arguments, for: info, to: .delete),
            let review = app.reviews?.presentedStore(for: project) ?? project.review
        else {
            switch await app.runInHost(tool, arguments: arguments, agentID: agentID) {
            case .success(let answer): return answer.result
            case .failure(let error):
                return .error(AppStore.hostToolFailure(tool, error, check: DrakkarMCPTools.listWorkspaces))
            }
        }
        let ask: ReviewStore.HostDeleteAsk = { facts throws(HostError) in
            let rows = app.workspaceRowsFacts(of: project)
            let answer = await app.runInHost(tool, arguments: arguments, agentID: agentID, rows: rows, change: facts)
            return try answer.get()
        }
        if project.workspaceGroup(of: workspace) != nil {
            return await review.deleteGroupForAgent(workspace, caller: agentID, ask: ask)
        }
        return await review.deleteForAgent(workspace, caller: agentID, ask: ask)
    }
}
