import DrakkarModel
import DrakkarServices
import Foundation

extension AgentWorkspaceBroker {
    /// `delete_workspace`: Review's Delete of one workspace of the caller's project, without a merge, for
    /// an agent the user asked to delete it.
    ///
    /// An agent in a workspace deletes its own and its child workspaces; the main checkout's agent deletes
    /// any workspace of the project. The answer says what went or why nothing did; the user sees Review's
    /// notices, with Undo.
    func deleteWorkspace(_ arguments: [String: JSONValue], for info: AgentInfo, agentID: String) async -> MCPToolResult
    {
        let workspace: WorkspaceModel
        switch target(of: arguments, for: info, to: .delete) {
        case .workspace(let found): workspace = found
        case .refused(let error): return error
        }
        guard let review = app?.reviews?.presentedStore(for: info.project) ?? info.project.review else {
            return .error("Drakkar's Review is not ready yet. Try again in a few seconds.")
        }
        if info.project.workspaceGroup(of: workspace) != nil {
            let deletion = await review.deleteGroupForAgent(workspace, caller: agentID)
            let isError =
                switch deletion.outcome {
                case .deleted, .deletesAfterTurn: false
                case .partly, .refused, .unknown: true
                }
            return MCPToolResult(text: Self.text(of: deletion), isError: isError)
        }
        let deletion = await review.deleteForAgent(workspace, caller: agentID)
        let isError =
            switch deletion.outcome {
            case .deleted, .deletesAfterTurn: false
            case .refused, .unknown: true
            }
        return MCPToolResult(text: Self.text(of: deletion), isError: isError)
    }

    /// The answer to `delete_workspace` for a workspace of several repositories, project by project.
    static func text(of deletion: AgentGroupDelete) -> String {
        deletion.answer(undo: TrashKeeper.undoWindow)
    }

    /// The answer to `delete_workspace`.
    static func text(of deletion: AgentDelete) -> String {
        deletion.answer(undo: TrashKeeper.undoWindow)
    }
}
