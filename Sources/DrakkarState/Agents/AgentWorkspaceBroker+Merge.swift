import DrakkarModel
import DrakkarServices
import Foundation

extension AgentWorkspaceBroker {
    /// `merge_workspace`: Review's Merge of one workspace of the caller's project, for an agent the user
    /// asked to merge.
    ///
    /// An agent in a workspace merges its own and its child workspaces; the main checkout's agent merges any
    /// workspace of the project. The answer is plain sentences the agent can act on; the user sees Review's
    /// notices.
    func mergeWorkspace(_ arguments: [String: JSONValue], for info: AgentInfo, agentID: String) async -> MCPToolResult {
        let workspace: WorkspaceModel
        switch target(of: arguments, for: info, to: .merge) {
        case .workspace(let found): workspace = found
        case .refused(let error): return error
        }
        guard let review = app?.reviews?.presentedStore(for: info.project) ?? info.project.review else {
            return .error("Drakkar's Review is not ready yet. Try again in a few seconds.")
        }
        // Its projects merge together, each into its own target: one repository's Merge would take the root's alone.
        if info.project.workspaceGroup(of: workspace) != nil {
            return await mergeGroup(workspace, in: review, arguments: arguments, agentID: agentID)
        }
        return await merge(workspace, in: review, arguments: arguments, agentID: agentID)
    }

    /// Merges the workspace of several repositories found and allowed for `merge_workspace`, project by project.
    private func mergeGroup(
        _ workspace: WorkspaceModel,
        in review: ReviewStore,
        arguments: [String: JSONValue],
        agentID: String
    ) async -> MCPToolResult {
        let title: String?
        switch ChildMergeMessage.title(from: arguments["title"]) {
        case .success(let read): title = read
        case .failure(let problem): return .error(problem.message)
        }
        let result = await review.mergeGroupForAgent(
            workspace,
            deleteAfter: arguments["delete"]?.boolValue ?? false,
            title: title,
            caller: agentID
        )
        return MCPToolResult(text: result.answer(undo: TrashKeeper.undoWindow), isError: !result.isMerged)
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

    /// Merges the workspace found and allowed for `merge_workspace` as its other arguments ask.
    private func merge(
        _ workspace: WorkspaceModel,
        in review: ReviewStore,
        arguments: [String: JSONValue],
        agentID: String
    ) async -> MCPToolResult {
        let deleteAfter = arguments["delete"]?.boolValue ?? false
        let title: String?
        switch ChildMergeMessage.title(from: arguments["title"]) {
        case .success(let read): title = read
        case .failure(let problem): return .error(problem.message)
        }
        let merge = await review.mergeForAgent(
            workspace,
            deleteAfter: deleteAfter,
            title: title,
            caller: agentID
        )
        return MCPToolResult(text: Self.text(of: merge), isError: merge.isError)
    }

    /// The answer to `merge_workspace`: what happened, then what the agent can do next.
    static func text(of merge: AgentMerge) -> String {
        merge.answer(undo: TrashKeeper.undoWindow)
    }
}
