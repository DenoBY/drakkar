import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension AgentWorkspaceBroker {
    /// `merge_workspace`, which this Mac's host answers: Review's Merge of one workspace of the caller's project, for an
    /// agent the user asked to merge.
    ///
    /// The window finds the workspace the call names by the rule the host goes by, holds it for the Merge and tells
    /// what only it knows; the host decides and words the answer, and the window shows what it did as Review's own
    /// Merge, with the Delete after it. Without the window's Review, or a workspace it finds, the host refuses.
    func mergeWorkspace(_ arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        let tool = DrakkarMCPTools.mergeWorkspace
        guard let app, info(forAgent: agentID) != nil else { return refusal(forAgent: agentID) }
        await app.services.preferences?.flush()
        await app.groupRecords.flush()
        // Re-check after await: the pane may have closed or retired meanwhile, or moved to another workspace's tab.
        guard let info = info(forAgent: agentID) else { return refusal(forAgent: agentID) }
        let project = info.project
        guard case .workspace(let workspace) = target(of: arguments, for: info, to: .merge),
            let review = app.reviews?.presentedStore(for: project) ?? project.review
        else { return await hostAnswer(tool, arguments, agentID: agentID) }
        let ask: ReviewFinish.HostChangeAsk = { facts throws(HostError) in
            let context = ToolContext.pane(.change(facts, rows: nil))
            return try await app.runInHost(tool, arguments: arguments, agentID: agentID, context: context).get()
        }
        let deleteAfter = arguments["delete"]?.boolValue ?? false
        // Its projects merge together, each into its own target: one repository's Merge would take the root's alone.
        if project.groups.workspaceGroup(of: workspace) != nil {
            // The conflict Review keeps for Resolve shows the agent's title; one that does not read is the host's to
            // refuse.
            let title = (try? ChildMergeMessage.title(from: arguments["title"]).get()) ?? nil
            return await review.groupFinish.mergeGroupForAgent(
                workspace,
                deleteAfter: deleteAfter,
                title: title,
                caller: agentID,
                ask: ask
            )
        }
        return await review.finish.mergeForAgent(workspace, deleteAfter: deleteAfter, caller: agentID, ask: ask)
    }

    /// The host's answer to `tool` of the agent of `agentID` with no Merge or Delete the window holds a workspace for:
    /// a workspace the call names that the window does not find, or a project whose Review is not ready.
    func hostAnswer(_ tool: String, _ arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        switch await app?.runInHost(tool, arguments: arguments, agentID: agentID, context: .agent) {
        case .success(let answer)?: answer.result
        case .failure(let error)?: .error(AppStore.hostToolFailure(tool, error, check: DrakkarMCPTools.listWorkspaces))
        case nil: refusal(forAgent: agentID)
        }
    }

    /// The workspace a call names, or the error when there is none or the caller may not act on it.
    enum ToolTarget {
        case workspace(WorkspaceModel)
        case refused(MCPToolResult)
    }

    /// Finds the workspace `arguments` name, the caller's own when they name none, and checks that the
    /// caller may `action` it, by the rule the engine goes by too.
    func target(of arguments: [String: JSONValue], for info: AgentInfo, to action: WorkspaceToolAction) -> ToolTarget {
        switch action.target(of: arguments, from: info.workspace, in: Self.places(of: info.project)) {
        case .success(let found): .workspace(found)
        case .failure(let refusal): .refused(.error(refusal.message))
        }
    }

    /// The workspaces of `project` as the rule of who may act on which reads them: a worktree that is no workspace,
    /// such as an agent's copy, merges into none.
    static func places(of project: ProjectStore) -> WorkspaceToolAction.Places<WorkspaceModel> {
        WorkspaceToolAction.Places(
            project: project.project.name,
            find: { project.workspaces(toolNamed: $0) },
            named: { WorkspaceToolAction.Named(name: project.toolName(of: $0), branch: $0.branch, path: $0.path) },
            isMain: \.isMain,
            isSame: { $0 === $1 },
            parent: { project.mergeParent(of: $0) }
        )
    }
}
